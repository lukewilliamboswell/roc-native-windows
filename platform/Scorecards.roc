import Radix
import PlotFrame as Frame
import PlotTrend
import Viz

## Compare measures with independent units, directions, display conventions and benchmarks.
Scorecards := [].{
	Amount : [Value(F64), Missing(Str), Suppressed]
	Direction : [HigherBetter, LowerBetter]
	Measure : {
		key : Str,
		label : Str,
		unit : Str,
		direction : Direction,
		encoding : [Number, Magnitude, RankHeatmap, Quarters, Sparkline],
	}
	Reading : { metric : Str, value : [Value(F64), Missing(Str), Suppressed, History(List(Amount))] }
	Participant : { key : Str, label : Str, role : [Peer, Benchmark], readings : List(Reading) }
	ScorecardProps := {
		frame : Frame.Frame,
		measures : List(Measure),
		participants : List(Participant),
		order : [InputOrder, BestFirst(Str), WorstFirst(Str)] ?? InputOrder,
	}

	## Benchmark rows stay at the top, outside the peer ranks and scales.
	scorecard : ScorecardProps -> Try(Viz.Plan, Frame.Error)
	scorecard = |props| {
		frame = props.frame
		Frame.validate(frame, props.participants.map(|row| row.key))?
		Frame.unique(props.measures.map(|metric| metric.key))?
		var $benchmarks = []
		var $peers = []
		var $period_counts = Dict.empty()
		for row in props.participants {
			Frame.unique(row.readings.map(|r| r.metric))?
			if row.readings.len() != props.measures.len() {
				return Err(InvalidCount(row.key))
			}
			var $readings = Dict.empty()
			for reading in row.readings {
				$readings = $readings.insert(reading.metric, reading)
			}
			var $values = Dict.empty()
			for metric in props.measures {
				reading = $readings.get(metric.key) ? |_| MissingKey(metric.key)
				value = validate(reading, metric)?
				match reading.value {
					History(samples) => {
						expected = $period_counts.get(metric.key) ?? samples.len()
						if expected != samples.len() {
							return Err(InvalidCount(metric.key))
						}
						$period_counts = $period_counts.insert(metric.key, expected)
					}
					_ => {}
				}
				$values = $values.insert(metric.key, value)
			}
			entry = { key: row.key, label: row.label, values: $values, benchmark: row.role == Benchmark }
			if row.role == Benchmark {
				$benchmarks = $benchmarks.append(entry)
			}
			else {
				$peers = $peers.append(entry)
			}
		}
		if $peers.is_empty() {
			return Err(InvalidCount("peers"))
		}
		var $columns = []
		var $headers = []
		for metric in props.measures {
			column = prepare(metric, $peers)?
			$columns = $columns.append(column)
			$headers = $headers.append(column.caption)
		}
		sorted = match props.order {
			InputOrder => $peers
			BestFirst(key) | WorstFirst(key) => {
				by = props.measures.find_first(|m| m.key == key) ? |_| MissingKey(key)
				ranked($peers, { by, reverse: props.order == WorstFirst(key) })
			}
		}
		rows = $benchmarks.concat(sorted)
		label_width = (frame.width * 0.24).min(174)
		step = (frame.width - label_width - 8) / props.measures.len().to_f32()
		height = (frame.height - 46) / rows.len().to_f32()
		if step < 58 or height < 22 {
			return Err(InvalidSize)
		}
		var $marks = []
		var $x = label_width
		for column in $columns {
			at = $x + step * 0.5
			$marks = $marks.append(Frame.text(Viz.fit_label(column.measure.label, step - 8, 12), { x: at, y: 10, align: Mid }))
				.append(Frame.text(Viz.fit_label(column.suffix, step - 8, 12), { x: at, y: 27, align: Mid }))
			$x = $x + step
		}
		var $table = []
		var $y = 40.0.F32
		for entry in rows {
			if entry.benchmark {
				$marks = $marks.append(Viz.Mark.{ shape: Box({ x: 3, y: $y, w: frame.width - 6, h: height - 2 }), token: "@viz.axis*0.10" })
			}
			label = if (entry.benchmark) "${entry.label} †" else entry.label
			$marks = $marks.append(Frame.text(Viz.fit_label(label, label_width - 12, 12), { x: 6, y: $y + height * 0.5, align: Start }))
			var $cells = []
			$x = label_width
			for column in $columns {
				cell = draw_cell(column, { frame, row: entry, rect: Viz.Rect.{ x: $x + 3, y: $y + 2, w: step - 6, h: height - 4 } })
				$marks = $marks.concat(cell.marks)
				$cells = $cells.append(cell.note)
				$x = $x + step
			}
			$table = $table.append(Viz.Row.{ key: entry.key, label, cells: $cells })
			$y = $y + height
		}
		Ok(Frame.finish(frame, { description: "↑ Higher is better, ↓ lower is better. † Benchmarks have no rank.", marks: $marks, columns: $headers, rows: $table }))
	}

	Kpi : { key : Str, label : Str, unit : Str, direction : Direction, current : Amount, benchmark : Amount }
	KpiProps := {
		frame : Frame.Frame,
		indicators : List(Kpi),
	}

	## Show the raw change in units, including when the reference value is zero.
	kpi_strip : KpiProps -> Try(Viz.Plan, Frame.Error)
	kpi_strip = |props| {
		frame = props.frame
		Frame.validate(frame, props.indicators.map(|k| k.key))?
		columns = (frame.width / 156).round_to_i64_try().map_ok(|i| i.max(1).to_u64_wrap()).map_ok(|i| i.min(props.indicators.len())) ?? 1
		rows = (props.indicators.len() + columns - 1) // columns
		w = frame.width / columns.to_f32()
		h = frame.height / rows.to_f32()
		if h < 76 {
			return Err(InvalidSize)
		}
		var $marks = []
		var $table = []
		var $i = 0.U64
		for k in props.indicators {
			for n in [k.current, k.benchmark] {
				match n {
					Value(v) if !v.is_finite() => return Err(NonFinite(k.key))
					_ => {}
				}
			}
			x = ($i % columns).to_f32() * w
			y = ($i // columns).to_f32() * h
			current = text(frame, k.current)
			benchmark = text(frame, k.benchmark)
			change = match (k.current, k.benchmark) {
				(Value(a), Value(b)) => {
					delta = a - b
					if !delta.is_finite() {
						return Err(NonFinite(k.key))
					}
					better = if (k.direction == HigherBetter) delta > 0 else delta < 0
					token = if (delta == 0) "@viz.axis" else if (better) "@viz.positive" else "@viz.negative"
					status = if (delta == 0) "On target" else if (better) "Ahead" else "Behind"
					{ amount: Frame.number(frame, delta), status, token }
				}
				_ => { amount: "—", status: "No comparison", token: "@viz.axis" }
			}
			label = "${k.label} · ${current} ${k.unit} · Target ${benchmark} · ${change.status} · ${change.amount}"
			gap = if (h >= 112) 25.0.F32 else 19.0.F32
			center = if (h >= 112) y + h * 0.5 - 12 else y + h * 0.5
			$marks = $marks.append(Viz.Mark.{ shape: Box({ x: x + 4, y: y + 4, w: w - 8, h: h - 8 }), token: "@viz.axis*0.08", key: k.key, label })
				.append(Viz.Mark.{ shape: Box({ x: x + 4, y: y + 4, w: 4, h: h - 8 }), token: change.token })
				.append(Frame.text(Viz.fit_label(k.label, w - 22, 12), { x: x + 14, y: center - gap, align: Start }))
				.append(Viz.Mark.{ shape: Text({ text: Viz.fit_label("${current} ${k.unit}", w - 22, 17), size: 17, x: x + 14, y: center, anchor: Left }), token: "@viz.title" })
				.append(Frame.text(Viz.fit_label("${change.status} · ${change.amount}", w - 22, 12), { x: x + 14, y: center + gap, align: Start }))
			if h >= 112 {
				$marks = $marks.append(Frame.text(Viz.fit_label("Target ${benchmark}", w - 22, 12), { x: x + 14, y: center + gap * 2, align: Start }))
			}
			$table = $table.append(Viz.Row.{ key: k.key, label: k.label, cells: [current, benchmark, change.amount, k.unit, change.status] })
			$i = $i + 1
		}
		Ok(Frame.finish(frame, { description: "Current minus target in each indicator’s units.", marks: $marks, rows: $table, columns: ["Current", "Target", "Change", "Units", "Status"] }))
	}

	Panel : { series : PlotTrend.Series, unit : Str, calendar : Str }
	MultipleProps := {
		frame : Frame.Frame,
		panels : List(Panel),
		levels : List(F64) ?? [],
		bands : [Confidence, Prediction] ?? Prediction,
	}

	## Reject mixed units and calendar conventions before sharing either axis.
	small_multiples : MultipleProps -> Try(Viz.Plan, Frame.Error)
	small_multiples = |props| {
		first = props.panels.first() ? |_| EmptyData
		for panel in props.panels {
			if panel.unit.is_empty() or panel.unit != first.unit {
				return Err(IncompatibleUnit(panel.series.key))
			}
			if panel.calendar.is_empty() or panel.calendar != first.calendar {
				return Err(IncompatibleCalendar(panel.series.key))
			}
		}
		result = PlotTrend.trend({ frame: props.frame, panels: props.panels.map(|panel| panel.series), unit: first.unit, levels: props.levels, bands: props.bands })?
		Ok({ ..result, description: "${first.calendar} · ${result.description}" })
	}
}

Value : { latest : Scorecards.Amount, history : List(Scorecards.Amount) }

Row : { key : Str, label : Str, benchmark : Bool, values : Dict(Str, Value) }

Column : { measure : Scorecards.Measure, ranks : Dict(Str, U64), count : U64, bounds : Frame.Domain, caption : Str, suffix : Str }

validate : Scorecards.Reading, Scorecards.Measure -> Try(Value, Frame.Error)
validate = |reading, metric| {
	samples = match reading.value {
		Value(v) => {
			if metric.encoding == Sparkline {
				return Err(InvalidMeasure(metric.key))
			}
			[Value(v)]
		}
		Suppressed => [Suppressed]
		Missing(why) => [Missing(why)]
		History(points) => {
			if metric.encoding != Sparkline {
				return Err(InvalidMeasure(metric.key))
			}
			points
		}
	}
	for amount in samples {
		match amount {
			Value(v) => {
				if !v.is_finite() {
					return Err(NonFinite(metric.key))
				}
				if metric.encoding == Quarters and ![0, 1, 2, 3, 4].contains(v) {
					return Err(InvalidRating(metric.key))
				}
			}
			_ => {}
		}
	}
	latest = samples.last() ? |_| InvalidCount(metric.key)
	Ok({ latest, history: samples })
}

lookup : Row, Str -> Value
lookup = |row, key| row.values.get(key) ?? crash "lookup: scorecard measures were checked"

ranked : List(Row), { by : Scorecards.Measure, reverse : Bool } -> List(Row)
ranked = |peers, p| {
	descending = (p.by.direction == HigherBetter) != p.reverse
	Radix.order(
		peers,
		|row| match lookup(row, p.by.key).latest {
			Value(amount) => if (descending) U64.highest - Radix.float(amount) else Radix.float(amount)
			_ => U64.highest
		},
	)
}

prepare : Scorecards.Measure, List(Row) -> Try(Column, Frame.Error)
prepare = |metric, peers| {
	var $values = []
	var $ranks = Dict.empty()
	var $count = 0.U64
	var $rank = 0.U64
	var $previous = 0.0.F64
	for row in ranked(peers, { by: metric, reverse: Bool.False }) {
		reading = lookup(row, metric.key)
		for sample in reading.history {
			match sample {
				Value(v) => {
					$values = $values.append(v)
				}
				_ => {}
			}
		}
		match reading.latest {
			Value(v) => {
				$count = $count + 1
				if $count == 1 or $previous != v {
					$rank = $count
				}
				$ranks = $ranks.insert(row.key, $rank)
				$previous = v
			}
			_ => {}
		}
	}
	if metric.encoding == Magnitude or $values.is_empty() {
		$values = $values.append(0.0)
	}
	bounds = Frame.domain($values, metric.key)?
	arrow = if (metric.direction == HigherBetter) "↑" else "↓"
	suffix = "${metric.unit} ${arrow}"
	Ok({ measure: metric, bounds, count: $count, ranks: $ranks, caption: "${metric.label} ${suffix}", suffix })
}

text : Frame.Frame, Scorecards.Amount -> Str
text = |frame, amount| match amount {
	Value(v) => Frame.number(frame, v)
	Missing(why) => "Missing · ${why}"
	Suppressed => "Suppressed"
}

draw_cell : Column, { frame : Frame.Frame, row : Row, rect : Viz.Rect } -> { marks : List(Viz.Mark), note : Str }
draw_cell = |column, p| {
	key = p.row.key
	metric = column.measure
	value = lookup(p.row, metric.key)
	r = p.rect
	middle = r.y + r.h * 0.5
	center = r.x + r.w * 0.5
	displayed = text(p.frame, value.latest)
	label = "${p.row.label} · ${column.caption} · ${displayed}"
	base = Viz.Mark.{ shape: Box(r), key, part: metric.key, label, token: "@viz.paper*0.02" }
	var $marks = [base]
	var $note = displayed
	var $caption = displayed
	var $x = center
	var $space = r.w - 4
	if p.row.benchmark {
		match (metric.encoding, value.latest) {
			(Sparkline, _) => {
				$note = Str.join_with(value.history.map(|v| text(p.frame, v)), " → ")
			}
			(Quarters, Value(_)) => {
				$note = "${displayed}/4"
				$caption = $note
			}
			_ => {}
		}
	} else {
		match (metric.encoding, value.latest) {
			(RankHeatmap, Value(_)) => {
				rank = column.ranks.get(key) ?? crash "draw_cell: known peer has a rank"
				level = if (column.count == 1) 3 else 5 - ((rank - 1) * 4 // (column.count - 1))
				$note = "${displayed} · #${rank.to_str()}"
				$caption = $note
				$marks = [{ ..base, token: "@viz.seq.${level.to_str()}*0.54", label: "${label} · rank ${rank.to_str()}" }]
			}
			(Magnitude, Value(n)) => {
				scale = { low: column.bounds.low, high: column.bounds.high, start: r.x + 1, end: r.x + r.w - 1 }
				zero = Frame.project(scale, 0.0)
				x = Frame.project(scale, n)
				if x != zero {
					$marks = $marks.append(Viz.Mark.{ token: "@viz.1*0.32", shape: Box({ x: x.min(zero), y: r.y + 2, w: (x - zero).abs(), h: r.h - 4 }) })
				}
				$marks = $marks.append(Frame.rule({ x1: zero, y1: r.y, x2: zero, y2: r.y + r.h }))
			}
			(Quarters, Value(n)) => {
				level = (n.round_to_i64_try() ?? 0).to_u64_wrap()
				radius = (r.h * 0.40).min(10)
				cx = center - 14
				var $circle = []
				for i in 0.U64..<33 {
					angle = F64.tau * (i.to_f64() / 32.0 - 0.25)
					$circle = $circle.append(Viz.Point.{ x: cx + radius * angle.cos().to_f32_wrap(), y: middle + radius * angle.sin().to_f32_wrap() })
				}
				if level > 0 {
					wedge = [Viz.Point.{ x: cx, y: middle }].concat($circle.take_first(level * 8 + 1))
					$marks = $marks.append(Viz.Mark.{ shape: Polygon(wedge), token: "@viz.1" })
				}
				$marks = $marks.append(Viz.Mark.{ shape: Line($circle), token: "@viz.axis" })
				$x = center + 12
				$space = 28
				$note = "${displayed}/4"
				$caption = $note
			}
			(Sparkline, _) if value.history.len() > 1 => {
				trace = sparkline(value.history, { rect: r, bounds: column.bounds })
				$marks = $marks.concat(trace)
				$x = r.x + r.w - 21
				$space = 42
				$note = Str.join_with(value.history.map(|v| text(p.frame, v)), " → ")
			}
			_ => {}
		}
	}
	$marks = $marks.append(Frame.text(Viz.fit_label($caption, $space, 12), { x: $x, y: middle, align: Mid }))
	{ marks: $marks, note: $note }
}

sparkline : List(Scorecards.Amount), { rect : Viz.Rect, bounds : Frame.Domain } -> List(Viz.Mark)
sparkline = |points, p| {
	r = p.rect
	step = (r.w - 48) / (points.len() - 1).to_f32()
	scale = { low: p.bounds.low, high: p.bounds.high, start: r.y + r.h - 3, end: r.y + 3 }
	var $prior = Gap
	var $marks = []
	var $x = r.x + 2
	for point in points {
		match point {
			Value(v) => {
				y = Frame.project(scale, v)
				next = Viz.Point.{ x: $x, y }
				match $prior {
					Gap => {}
					At(pt) => {
						$marks = $marks.append(Viz.Mark.{ shape: Line([pt, next]), token: "@viz.2", foreground: Bool.True })
					}
				}
				$marks = $marks.append(Viz.Mark.{ shape: Dot({ x: $x, y, r: 1.8 }), token: "@viz.2" })
				$prior = At(next)
			}
			_ => {
				$prior = Gap
			}
		}
		$x = $x + step
	}
	$marks
}

## Benchmarks stay pinned. Lower-is-better rank ignores suppression, preserves ties and skips the next rank.
expect {
	participant = |key, value| { key, label: key, role: Peer, readings: [{ metric: "time", value: Value(value) }] }
	first = participant("First", 1.004.F64)
	p = Scorecards.ScorecardProps.{
		frame: { title: "Fulfilment" },
		measures: [{ key: "time", label: "Delay", unit: "min", encoding: RankHeatmap, direction: LowerBetter }],
		participants: [first, participant("B", 1.001), participant("A", 1.001), { ..participant("Plan", 0.2), role: Benchmark }, { key: "Hold", label: "Hold", role: Peer, readings: [{ metric: "time", value: Suppressed }] }],
		order: BestFirst("time"),
	}
	match Scorecards.scorecard(p) {
		Ok(plan) => plan.rows.map(|r| r.key) == ["Plan", "B", "A", "First", "Hold"] and plan.rows.map(|r| r.cells) == [["0.2"], ["1 · #1"], ["1 · #1"], ["1 · #3"], ["Suppressed"]]
		Err(_) => Bool.False
	}
}

## Invalid ratings are rejected instead of rounded or clipped.
expect Scorecards.scorecard({ frame: { title: "Satisfaction" }, measures: [{ key: "q", label: "Quality", unit: "", encoding: Quarters, direction: HigherBetter }], participants: [{ key: "a", label: "A", role: Peer, readings: [{ metric: "q", value: Value(2.7) }] }] }) == Err(InvalidRating("q"))

## A missing period interrupts a sparkline and stays in its semantic row.
expect {
	p = Scorecards.scorecard({ frame: { title: "Spend" }, measures: [{ key: "q", label: "Spend", unit: "USD", encoding: Sparkline, direction: LowerBetter }], participants: [{ key: "a", label: "A", role: Peer, readings: [{ metric: "q", value: History([Value(20), Missing("not filed"), Value(40)]) }] }] })
	match p {
		Ok(plan) => !plan.marks.any(
			|m| match m.shape {
				Line(_) => Bool.True
				_ => Bool.False
			},
		) and plan.rows.first().map_ok(|row| row.cells) == Ok(["20 → Missing · not filed → 40"])
		Err(_) => Bool.False
	}
}

## Each scorecard cell emits exactly one keyed mark so selection borders never double up.
expect {
	match Scorecards.scorecard({
		frame: { title: "Committee" },
		measures: [
			{ key: "impact", label: "Impact", unit: "pts", encoding: Magnitude, direction: HigherBetter },
			{ key: "ready", label: "Ready", unit: "lvl", encoding: Quarters, direction: HigherBetter },
			{ key: "trend", label: "Trend", unit: "pts", encoding: Sparkline, direction: HigherBetter },
		],
		participants: [
			{
				key: "a",
				label: "Alpha",
				role: Peer,
				readings: [
					{ metric: "impact", value: Value(75) },
					{ metric: "ready", value: Value(3) },
					{ metric: "trend", value: History([Value(60), Value(75), Value(80)]) },
				],
			},
		],
	}) {
		Ok(plan) => plan.marks.count_if(|m| m.key == "a" and m.part == "impact") == 1
			and plan.marks.count_if(|m| m.key == "a" and m.part == "ready") == 1
			and plan.marks.count_if(|m| m.key == "a" and m.part == "trend") == 1
		Err(_) => Bool.False
	}
}

## Truncated histories need explicit gaps before sharing positions.
expect {
	peer = |key, samples| { key, label: key, role: Peer, readings: [{ metric: "volume", value: History(samples) }] }
	Scorecards.scorecard({ frame: { title: "Weekly parcels" }, measures: [{ key: "volume", label: "Parcels", unit: "", direction: HigherBetter, encoding: Sparkline }], participants: [peer("a", [Value(1), Value(2)]), peer("b", [Value(3)])] }) == Err(InvalidCount("volume"))
}

## The reference can equal zero without a fabricated percentage change.
expect Scorecards.kpi_strip({ frame: { title: "Status" }, indicators: [{ key: "c", label: "Claims", unit: "cases", direction: LowerBetter, current: Value(2), benchmark: Value(0) }] }).map_ok(|plan| plan.rows.map(|r| r.cells)) == Ok([["2", "0", "2", "cases", "Behind"]])

## Monthly and fiscal calendars or mismatched units cannot share axes silently.
expect {
	a : Scorecards.Panel
	a = { calendar: "Calendar month", unit: "USD", series: { key: "one", label: "A", periods: [{ x: 1, key: "p", label: "Jan", value: Observed(3) }] } }
	b = { ..a, series: { key: "two", label: "B", periods: [{ x: 1, key: "q", label: "Jan", value: Observed(4) }] } }
	Scorecards.small_multiples({ frame: { title: "Series" }, panels: [a, { ..b, unit: "EUR" }] }) == Err(IncompatibleUnit("two")) and Scorecards.small_multiples({ frame: { title: "Series" }, panels: [a, { ..b, calendar: "Fiscal month" }] }) == Err(IncompatibleCalendar("two"))
}
