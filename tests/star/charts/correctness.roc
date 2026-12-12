app [target] {
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
	viz: "../../../build/star/platform/test.roc",
}

import viz.ChartCore
import viz.ChartPicks
import viz.Charts
import viz.Viz
import viz.Primitive
import star.Fuzz

## The seed keeps the selected family stable as the fuzzer shrinks its rows.
check : List(U8) -> Try({}, Str)
check = |bytes| {
	seed = bytes.first() ?? 0
	values = bytes.drop_first(1)
	match (seed // 8) % 8 {
		0 => check_bars(values, seed)
		1 => check_comparison(values, seed)
		2 => check_bridge(values)
		3 => check_distribution(values)
		4 => check_line(values, seed)
		5 => check_labels(values, seed)
		6 => check_picks(values, seed)
		_ => check_invalid(values, seed)
	}
}

target = Fuzz.target_with({
	name: "chart-plans",
	generator: Fuzz.list(Fuzz.u8, 33),
	test: |bytes| match check(bytes) {
		Ok({}) => Fuzz.keep
		Err(reason) => crash reason
	},
	show: |bytes| Str.inspect(bytes),
	examples: [
		Fuzz.example({ name: "signed stacks", revision: "1", make: || [1, 0, 45, 70, 131, 207, 255] }),
		Fuzz.example({ name: "tied ranks", revision: "1", make: || [12, 3, 6, 3, 6, 1] }),
		Fuzz.example({ name: "negative balance", revision: "1", make: || [16, 28, 0, 129, 255] }),
		Fuzz.example({ name: "quartile outlier", revision: "1", make: || [24, 5, 5, 5, 5] }),
		Fuzz.example({ name: "adjacent peaks", revision: "1", make: || [32, 255, 0, 255, 0, 255, 0, 255, 0] }),
		Fuzz.example({ name: "shared boundaries", revision: "1", make: || [43, 0, 11, 32, 43, 31] }),
		Fuzz.example({ name: "colliding keys", revision: "1", make: || [48, 1, 1, 1] }),
		Fuzz.example({ name: "zero denominator", revision: "1", make: || [63, 0] }),
	],
})

## Two fixed endpoints put zero halfway along either signed axis.
## In a normalized stack the same plot spans zero to one instead.
check_bars : List(U8), U8 -> Try({}, Str)
check_bars = |values, seed| {
	layout : Charts.BarLayout
	layout = match seed % 3 {
		0 => GroupedBars
		1 => StackedBars
		_ => NormalizedBars
	}
	horizontal = seed % 2 == 0
	normalized = layout == NormalizedBars
	a = (if (normalized) [1.F64, 100] else [-100, 100]).concat(values.map(|v| (v % 51).to_f64() - if (normalized) 0 else 25))
	b = [0.F64, 0].concat(values.map(|v| (v // 6).to_f64() + if (normalized) 1 else -20))
	keys = a.map_with_index(|_, i| "unit-${i.to_str()}")
	props = Charts.BarSceneProps.{
		title: "Sales & <cost>",
		revision: seed.to_u64(),
		categories: keys.map(|_| "Shared"),
		category_keys: keys,
		series: [{ key: "a", label: "A", values: a }, { key: "b", label: "B", values: b }],
		orientation: if (horizontal) HorizontalBars else VerticalBars,
		layout,
	}
	plan = Charts.bar_plan(props) ? |e| Str.inspect(e)
	bars = plan.marks.keep_if(|m| m.part == "bar")
	if plan.revision != seed.to_u64() or plan.columns != ["A", "B"] or bars.len() != 2 * keys.len() or plan.rows.len() != keys.len() {
		return Err("bar plan lost a mark, a row or the revision")
	}
	zero = if (normalized) (if (horizontal) 88.F32 else 244) else if (horizontal) 356 else 130
	span = if (horizontal) 536.F32 else -228
	for i in 0.U64..<keys.len() {
		key = keys.get(i) ? |_| "missing category"
		left = a.get(i) ? |_| "missing A"
		right = b.get(i) ? |_| "missing B"
		if plan.rows.get(i) != Ok(Viz.Row.{ key, label: "Shared", cells: [left.to_str(), right.to_str()] }) {
			return Err("table must preserve original values and ids")
		}
		denominator = if (normalized) left + right else 200
		for j in 0.U64..<2 {
			mark = bars.get(i * 2 + j) ? |_| "missing bar"
			if mark.key != key or mark.series != (if (j == 0) "a" else "b") or mark.label.is_empty() {
				return Err("bar lost its identity")
			}
			amount = if (j == 0) left else right
			base = if (j == 1 and layout != GroupedBars and ((left >= 0 and right >= 0) or (left < 0 and right < 0))) left else 0
			start = zero + span * (base / denominator).to_f32_wrap()
			end = zero + span * ((base + amount) / denominator).to_f32_wrap()
			match mark.shape {
				Box(rect) => {
					pos = if (horizontal) rect.x else rect.y
					length = if (horizontal) rect.w else rect.h
					if !(rect.w >= 0 and rect.h >= 0 and (pos - start.min(end)).abs() < 0.001 and (pos + length - start.max(end)).abs() < 0.001) {
						return Err("bar ${seed.to_str()} #${i.to_str()} ${Str.inspect(rect)} differs from ${start.to_str()} to ${end.to_str()}")
					}
				}
				_ => return Err("expected rectangular bars")
			}
		}
	}
	Ok({})
}

## All six arrangements preserve keys and project signed or normalized intervals.
expect {
	for i in 0.U8..<6 {
		check_bars([0, 25, 51, 90, 180, 255], i)?
	}
	Bool.True
}

## Fit every mode to [-100, 100] using a low observation and a high target.
## Generated points stay inside both the absolute and difference domains.
check_comparison : List(U8), U8 -> Try({}, Str)
check_comparison = |values, seed| {
	mode = match seed % 5 {
		0 => Dumbbell
		1 => Slope
		2 => Ranking
		3 => Variance
		_ => Lollipop
	}
	observations = [{ key: "low", left: 0.I64, right: -100.I64 }].concat(values.map_with_index(|v, i| { key: i.to_str(), left: (v % 12).to_i64() - 6, right: (v // 2).to_i64() - 64 }))
	props = Charts.PairProps.{
		title: "Forecast",
		target: Target(100),
		rows: observations.map(|o| Charts.Pair.{ key: o.key, label: "Site", left: Value(o.left.to_f64()), right: Value(o.right.to_f64()) }),
	}
	plan = (
		match mode {
			Dumbbell => Charts.dumbbell(props)
			Slope => Charts.slope(props)
			Ranking => Charts.ranking(props)
			Variance => Charts.variance(props)
			Lollipop => Charts.lollipop(props)
		}
	) ? |e| Str.inspect(e)
	all_marks = plan.marks.keep_if(|m| !m.key.is_empty())
	paired = mode == Dumbbell or mode == Slope
	if plan.rows.len() != observations.len() or all_marks.len() != observations.len() * (if (paired) 3 else 1) {
		return Err("missing comparison rows or marks")
	}
	var $previous = 100.I64
	var $seen = Set.empty()
	for row in plan.rows {
		o = observations.find_first(|obs| obs.key == row.key) ? |_| "unrelated row"
		delta = o.right - o.left
		if $seen.contains(row.key) or row.cells != [o.left.to_str(), o.right.to_str(), delta.to_str()] {
			return Err("comparison lost a key or reported an incorrect difference")
		}
		$seen = $seen.insert(row.key)
		if mode == Ranking and o.right > $previous {
			return Err("ranking must descend by forecast")
		}
		$previous = o.right
		marks = all_marks.keep_if(|m| m.key == row.key)
		if paired {
			match marks {
				[gap, first, last] if gap.part == "gap" and first.part == "left" and last.part == "right" => {
					match (gap.shape, first.shape, last.shape) {
						(Line([a, b]), Dot(dot), Box(box)) => {
							if a.x != dot.x or a.y != dot.y or b.x != box.x + box.w / 2 or b.y != box.y + box.h / 2 {
								return Err("connector must join both keyed endpoints")
							}
							if mode == Slope {
								if a.x != 190 or b.x != 530 or (a.y - (143.5 - 1.115 * o.left.to_f32())).abs() > 0.001 or (b.y - (143.5 - 1.115 * o.right.to_f32())).abs() > 0.001 {
									return Err("slope must share the same vertical axis")
								}
							} else if a.y != b.y or (a.x - (360 + 1.7 * o.left.to_f32())).abs() > 0.001 or (b.x - (360 + 1.7 * o.right.to_f32())).abs() > 0.001 {
								return Err("dumbbell must share the same baseline")
							}
						}
						_ => return Err("expected connected endpoints")
					}
				}
				_ => return Err("paired mark lost its part")
			}
		} else {
			x = 360.F32 + 1.7 * (if (mode == Variance) delta else o.right).to_f32()
			match marks.map(|m| m.shape) {
				[Dot(dot)] if mode == Lollipop and (dot.x - x).abs() < 0.001 => {}
				[Box(b)] if mode != Lollipop and (b.x - x.min(360)).abs() < 0.001 and (b.w - (x - 360).abs().max(0.5)).abs() < 0.001 => {}
				_ => return Err("comparison should use a signed zero baseline")
			}
		}
	}
	Ok({})
}

## A retained row can lack a mark. Withholding an endpoint also hides its change.
expect {
	props = Charts.PairProps.{
		title: "Q1",
		rows: [
			{ key: "a", label: "Office", left: Missing("Closed"), right: Value(3) },
			{ key: "b", label: "Office", left: Value(5), right: Suppressed },
		],
	}
	plan = Charts.dumbbell(props)?
	variance = Charts.variance(props)?
	plan.rows.map(|r| r.cells) == [["Closed", "3", "—"], ["5", "Suppressed", "Suppressed"]]
		and plan.marks.keep_if(|m| !m.key.is_empty()).map(|m| m.part) == ["right", "left"]
		and variance.marks.all(|m| m.key.is_empty())
}

## Test each bridge balance as a decimal string against an integer ledger.
check_bridge : List(U8) -> Try({}, Str)
check_bridge = |values| {
	var $steps = [Charts.BridgeStep.{ key: "open", label: "Open", kind: Opening(100) }]
	var $balances = ["1.00"]
	var $total = 100.I64
	for byte in values {
		delta = byte.to_i64() - 128
		$total = $total + delta
		$steps = $steps.append(Charts.BridgeStep.{ key: $steps.len().to_str(), label: "Net", kind: Change(delta) })
		$balances = $balances.append(money($total))
	}
	props = Charts.BridgeProps.{ title: "Cash", decimals: 2, steps: $steps.append(Charts.BridgeStep.{ key: "close", label: "Close", kind: Closing($total) }) }
	plan = Charts.bridge(props) ? |e| Str.inspect(e)
	if plan.rows.map(|row| row.cells.last()) != $balances.append(money($total)).map(|s| Ok(s)) or plan.marks.keep_if(|m| !m.key.is_empty()).map(|m| m.key) != props.steps.map(|s| s.key) {
		return Err("wrong bridge ledger or mark key")
	}
	wrong = $steps.append(Charts.BridgeStep.{ key: "end", label: "Close", kind: Closing($total + 1) })
	if Charts.bridge({ ..props, steps: wrong }) != Err(Mismatch({ key: "end", expected: $total, actual: $total + 1 })) {
		return Err("accepted a one-cent error")
	}
	Ok({})
}

money : I64 -> Str
money = |v| {
	cents = v.abs()
	sign = if (v < 0) "-" else ""
	"${sign}${(cents // 100).to_str()}.${((cents // 10) % 10).to_str()}${(cents % 10).to_str()}"
}

## Descending ranks, both paired comparisons and both zero-based comparisons agree.
expect {
	for i in 0.U8..<5 {
		check_comparison([1, 1, 19, 45, 128, 211, 255], i)?
	}
	Bool.True
}

## Include a sign change, a zero balance and a failed closing check.
expect check_bridge([28, 0, 129, 255]) == Ok({})

## Uniform bins cover the domain once, with the right boundary in the last bin.
## A sorted sample of length 4k+1 puts every quartile on an observed value.
check_distribution : List(U8) -> Try({}, Str)
check_distribution = |values| {
	sample = values.take_first((values.len() // 4) * 4).append(255).map(|byte| byte.to_f64())
	raw = sample.append(F64.nan)
	bins = ChartCore.histogram_bins(raw.append(-1).append(257), { rule: FixedCount(8), domain: Domain(256, 0) })
	if bins.len() != 8 {
		return Err("wrong bin count")
	}
	for i in 0.U64..<8 {
		bin = bins.get(i) ? |_| "missing bin"
		lo = 32 * i.to_f64()
		count = sample.keep_if(|x| lo <= x and x < lo + 32).len()
		if bin.x0 != lo or bin.x1 != lo + 32 or bin.count != count or (bin.density * 32 * sample.len().to_f64() - count.to_f64()).abs() > 1.0e-9 {
			return Err("histogram bin count or density diverged")
		}
	}
	sorted = sample.sort_with(|a, b| if (a > b) After else if (a < b) Before else Same)
	k = (sorted.len() - 1) // 4
	summary = Charts.compute_box_summary(raw) ? |_| "missing box"
	if summary.count != sorted.len() or Ok(summary.q1) != sorted.get(k) or Ok(summary.median) != sorted.get(2 * k) or Ok(summary.q3) != sorted.get(3 * k) {
		return Err("box quartiles diverged")
	}
	span = summary.q3 - summary.q1
	extreme = |x| 2 * (x - summary.q3) > 3 * span or 2 * (summary.q1 - x) > 3 * span
	inside = sorted.drop_if(extreme)
	if sorted.keep_if(extreme) != summary.outliers or inside.first() != Ok(summary.min_whisker) or inside.last() != Ok(summary.max_whisker) {
		return Err("wrong Tukey fences")
	}
	Ok({})
}

## Boundary values include the domain maximum and exclude nonfinite samples.
expect {
	check_distribution([0, 31, 32, 63, 64, 95, 96, 127, 128, 159, 160, 191, 192, 223, 224, 255])?
	check_distribution([5, 5, 5, 5])?
	ChartCore.histogram_bins([0, 1, 2], { domain: Domain(0, 2), rule: FixedCount(2) }).map(|b| b.count) == [1, 2] and Charts.compute_box_summary([F64.nan]) == Err(Empty)
}

## Fixed endpoints pin the line to opposite plot corners. Each generated
## observation is a sample at an integer time on this common axis.
check_line : List(U8), U8 -> Try({}, Str)
check_line = |values, seed| {
	samples = [0.U8].concat(values).append(255)
	points = samples.map_with_index(|v, i| ChartCore.Point2.{ x: i.to_f64(), y: v.to_f64() })
	series = Charts.LineSeries.{ key: "gap", label: "Gap", points }
	scene = Charts.line_scene({ title: "Daily", series: [series] })
	match scene.items.last() {
		Ok(VClipGroup({ clip, children: [VPath(path)] })) => {
			if path.elements.len() != samples.len() or clip.x != 52 or clip.y != 16 or clip.w != 572 or clip.h != 228 {
				return Err("line clip or point count changed")
			}
			for i in 0.U64..<samples.len() {
				y = samples.get(i) ? |_| "missing sample"
				x_px = 52 + 572 * i.to_f32() / (samples.len() - 1).to_f32()
				y_px = 244 - 228 * y.to_f32() / 255
				match path.elements.get(i) {
					Ok(MoveTo(52, 244)) if i == 0 => {}
					Ok(LineTo(x, v)) if i > 0 and (x - x_px).abs() < 0.001 and (v - y_px).abs() < 0.001 => {}
					_ => return Err("incorrect line projection")
				}
			}
		}
		_ => return Err("expected one clipped path")
	}
	target_x = (seed % 80).to_f64() / 2 - 2
	xs = points.map(|p| p.x)
	snap = ChartCore.snap_nearest_x(xs, target_x) ? |_| "empty snap"
	if xs.get(snap.index) != Ok(snap.x) or xs.any(|x| (x - target_x).abs() < (snap.x - target_x).abs()) {
		return Err("snap missed a closer observation")
	}
	budget = 4 + seed.to_u64() % 10
	for subset in [ChartCore.decimate_lttb(points, budget), ChartCore.decimate_min_max(points, budget)] {
		if subset.len() > budget or subset.first() != points.first() or subset.last() != points.last() {
			return Err("decimation lost an endpoint or exceeded the budget")
		}
		var $prev = -1.F64
		for p in subset {
			if p.x <= $prev or !points.contains(p) {
				return Err("decimation changed a sample or its order")
			}
			$prev = p.x
		}
	}
	Ok({})
}

## Even repeated extrema must keep temporal order during decimation.
expect check_line([255, 0, 255, 0, 255, 0, 255, 0, 255, 0], 0) == Ok({})

## Closed areas split at gaps. Wedges and rings have distinct starting points.
expect {
	area = ChartCore.area_polygon([{ x: 0, y0: 2, y1: 1 }, { x: 1, y0: 2, y1: 0 }, { x: 2, y0: 2, y1: F32.nan }, { x: 3, y0: 2, y1: 1 }, { x: 4, y0: 2, y1: 0 }], LinearCurve)
	pie = ChartCore.pie_wedge({ cx: 50, cy: 50, r: 30, start_rad: 0, end_rad: 2 })
	ring = ChartCore.donut_arc({ cx: 50, cy: 50, inner_r: 10, outer_r: 30, start_rad: 0, end_rad: 2 })
	area.keep_if(|el| el == Close).len() == 2 and pie.first() == Ok(MoveTo(50, 50)) and pie.get(1) == Ok(LineTo(50, 20)) and ring.first() == Ok(MoveTo(50, 20)) and ring.last() == Ok(Close)
}

## Compare measured text collision diagnostics against a pairwise rectangle
## oracle. Use shared labels, deliberately touching edges and negative origins.
check_labels : List(U8), U8 -> Try({}, Str)
check_labels = |values, seed| {
	w = (1 + seed % 100).to_f32()
	marks = values.map_with_index(|v, i| Viz.Mark.{ key: i.to_str(), shape: Text({ x: (v % 32).to_f32() * 4 - 8, y: (v // 32).to_f32() * 10, size: 8, anchor: TopLeft, text: "共通" }) })
	plan = Viz.Plan.{ title: "Labels", marks, width: 128, height: 64 }
	if Viz.requests(plan).len() > 1 {
		return Err("duplicate measurement request")
	}
	var $expected = []
	var $prior = []
	for mark in marks {
		match mark.shape {
			Text(t) => {
				if t.x < 0 or t.x + w > 128 or t.y > 54 {
					$expected = $expected.append({ key: mark.key, code: "label-bounds" })
				}
				if $prior.any(|p| p.y == t.y and (p.x - t.x).abs() < w) {
					$expected = $expected.append({ key: mark.key, code: "label-overlap" })
				}
				$prior = $prior.append(t)
			}
			_ => return Err("expected text")
		}
	}
	actual = Viz.layout_with(plan, [w])
	if actual.issues.map(|issue| { key: issue.key, code: issue.code }) != $expected {
		return Err("layout disagrees with exact rectangle intersections")
	}
	Ok({})
}

## Input order is incidental to keyed activation. Aa and B@ collide in the
## mark hash so the test also exercises deterministic collision handling.
check_picks : List(U8), U8 -> Try({}, Str)
check_picks = |values, seed| {
	revision = seed.to_u64()
	picks : List(Viz.Pick)
	picks = [Entity("Aa"), Entity("B@"), Entity("Aa")].concat(values.map_with_index(|v, i| Part({ key: v.to_str(), series: i.to_str(), part: "bar" })))
	index = ChartPicks.build([{ layer: "units", picks }], revision)
	reordered = ChartPicks.build([{ layer: "units", picks: picks.map_with_index(|_, i| picks.get(picks.len() - i - 1) ?? crash "check_picks: reverse index in range") }], revision)
	layer = index.get("units") ? |_| "missing layer"
	if Set.from_list(layer.ids).len() != picks.len() {
		return Err("painted marks share an id")
	}
	for i in 0.U64..<picks.len() {
		id = layer.ids.get(i) ? |_| "missing id"
		click = Primitive.decode_mark(Click, "units|${id.to_str()}|0|0|0|0|0||mouse")
		expected = picks.get(i) ? |_| "missing pick"
		if ChartPicks.resolve(reordered, click) != Ok(expected) {
			return Err("reordering changed activation")
		}
	}
	Ok({})
}

## A filtered entity remains selected until removal. Aggregate selections
## expire when a new revision changes membership.
expect {
	known = Set.from_list(["west"])
	ctx = { known, visible: Set.empty(), revision: 12.U64 }
	group = Group({ key: "west", query: "region", revision: 11.U64 })
	Viz.reconcile(Entity("west"), ctx) == { state: Filtered, value: Entity("west") }
		and Viz.reconcile(Entity("east"), ctx) == { state: Removed, value: Cleared }
		and Viz.reconcile(group, ctx) == { state: Expired, value: Cleared }
		and ChartPicks.resolve(Dict.empty(), Err(EmptyLayer)) == Err(InvalidEvent)
}

## Focus has priority over ordinary labels when only one fits. The exported
## table still contains every row and stale text stays out of the SVG.
expect {
	keys = ["a", "b"]
	marks = keys.map(|key| Viz.Mark.{ key, shape: Text({ x: 30, y: 10, text: "A&B" }) })
	rows = keys.map(|key| Viz.Row.{ key, label: "A&B", cells: ["<1>"] })
	p = Viz.Plan.{ width: 60, height: 20, title: "<Q1>", marks, columns: ["Count"], rows }
	fit = Viz.reflow(p, { widths: [54], focus: Entity("b") })
	note = Viz.annotate(fit, [{ key: "missing", text: "private" }])
	svg = Viz.svg(note)
	fit.marks.map(|m| m.key) == ["b"] and fit.rows == rows and note.issues.map(|e| e.code) == ["label-in-table", "stale-annotation"]
		and svg.contains("<title>&lt;Q1&gt;</title>") and svg.contains("A&amp;B") and svg.contains("<cell>&lt;1&gt;</cell>") and !svg.contains("private")
}

## Corrupt a single field and verify the planner reports the affected domain.
check_invalid : List(U8), U8 -> Try({}, Str)
check_invalid = |values, seed| {
	v = (values.first() ?? 0).to_f64()
	props = Charts.BarSceneProps.{ title: "Units", categories: ["a"], series: [{ key: "x", label: "X", values: [v] }] }
	case = match seed % 8 {
		0 => { bad: { ..props, width: F32.nan }, error: InvalidSize }
		1 => { bad: { ..props, categories: [] }, error: EmptyData }
		2 => { bad: { ..props, categories: ["a", "a"] }, error: DuplicateKey("a") }
		3 => { bad: { ..props, category_keys: [""] }, error: MissingKey("key") }
		4 => { bad: { ..props, categories: ["a", "b"] }, error: InvalidCount("x") }
		5 => { bad: { ..props, series: [{ key: "x", label: "X", values: [F64.nan] }] }, error: NonFinite("x") }
		6 => { bad: { ..props, layout: NormalizedBars, series: [{ key: "x", label: "X", values: [-v - 1] }] }, error: InvalidRange("x") }
		_ => { bad: { ..props, layout: NormalizedBars, series: [{ key: "x", label: "X", values: [0] }] }, error: InvalidBase("a") }
	}
	if Charts.bar_plan(case.bad) != Err(case.error) {
		return Err("invalid bar data accepted or misdiagnosed")
	}
	Ok({})
}

## Exercise the dispatch and all generated modes during ordinary roc test.
expect {
	for i in 0.U8..<64 {
		check([i, 0, 31, 32, 32, 1, 13, 155, 255, 40])?
	}
	Bool.True
}

## Numeric ranking is stable for ties, including signed zeros. Values that
## cannot be ranked stay at the end in the same order the user supplied.
expect {
	rows = [Missing("n/a"), Value(-1), Value(-0.0), Suppressed, Value(0), Value(2), Value(-1)].map_with_index(|right, i| Charts.Pair.{ key: i.to_str(), label: "Lane", left: Value(0), right })
	plan = Charts.ranking({ title: "Ties", rows })?
	plan.rows.map(|r| r.key) == ["5", "2", "4", "1", "6", "0", "3"]
}

## Hiding a series keeps raw table cells in category order.
## The clipped export contains exactly the visible bars.
expect {
	props = Charts.BarSceneProps.{
		title: "Sales",
		categories: ["same", "same"],
		category_keys: ["A", "B"],
		series: [{ key: "first", label: "One", values: [2, 7] }, { key: "second", label: "Two", values: [3, 8] }],
		visibility: ChartCore.SeriesVisibility.all_visible.toggle("first"),
	}
	plan = Charts.bar_plan(props)?
	scene = Charts.bar_scene(props)
	match scene.items.first()? {
		VClipGroup(group) => {
			rects = group.children.keep_if(
				|m| match m {
					VRect(_) => Bool.True
					_ => Bool.False
				},
			)
			rects.len() == 2 and scene.columns == ["Two"] and scene.metadata.map(|m| m.cells) == plan.rows.map(|r| r.cells) and scene.metadata.map(|m| m.key) == ["A", "B"]
		}
		_ => Bool.False
	}
}
