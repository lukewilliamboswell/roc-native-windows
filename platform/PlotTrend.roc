import PlotFrame as Frame
import Viz

## Time-ordered measurements and model envelopes on matched axes.
PlotTrend := [].{
	Interval : { low : F64, high : F64 }
	Period : { key : Str, label : Str, x : F64, value : [Observed(F64), Forecast({ estimate : F64, intervals : List(Interval) }), Missing(Str), Suppressed] }
	Series : { key : Str, label : Str, periods : List(Period) }
	TrendProps := {
		frame : Frame.Frame,
		unit : Str,
		panels : List(Series),
		bands : [Prediction, Confidence] ?? Prediction,
		levels : List(F64) ?? [],
		limits : [NoLimits, Control(Interval)] ?? NoLimits,
		windows : List({ label : Str, start : F64, end : F64 }) ?? [],
		events : List({ label : Str, x : F64 }) ?? [],
	}

	## Use identical time and value domains for every panel. Intervals go narrowest first.
	trend : TrendProps -> Try(Viz.Plan, Frame.Error)
	trend = |props| {
		frame = props.frame
		Frame.validate(frame, props.panels.map(|p| p.key))?
		if props.unit.is_empty() {
			return Err(MissingKey("unit"))
		}
		var $previous_level = 0.0.F64
		for level in props.levels {
			if !(level > $previous_level and level < 1) {
				return Err(InvalidOrder("levels"))
			}
			$previous_level = level
		}
		var $xs = []
		var $ys = []
		var $keys = []
		var $has_forecast = Bool.False
		for panel in props.panels {
			if panel.periods.is_empty() {
				return Err(InvalidCount(panel.key))
			}
			var $projecting = Bool.False
			var $previous = 0.0.F64
			var $first = Bool.True
			for period in panel.periods {
				if !period.x.is_finite() or (!$first and period.x <= $previous) {
					return Err(InvalidOrder(period.key))
				}
				$keys = $keys.append(period.key)
				$xs = $xs.append(period.x)
				$previous = period.x
				$first = Bool.False
				match period.value {
					Missing(_) | Suppressed => {}
					Observed(amount) => {
						if $projecting {
							return Err(InvalidOrder(period.key))
						}
						if !amount.is_finite() {
							return Err(NonFinite(period.key))
						}
						$ys = $ys.append(amount)
					}
					Forecast(point) => {
						$projecting = Bool.True
						$has_forecast = Bool.True
						if !point.estimate.is_finite() {
							return Err(NonFinite(period.key))
						}
						if point.intervals.len() != props.levels.len() {
							return Err(InvalidCount(period.key))
						}
						var $inner = { low: point.estimate, high: point.estimate }
						for interval in point.intervals {
							if !(interval.low <= $inner.low and interval.high >= $inner.high and interval.low.is_finite() and interval.high.is_finite()) {
								return Err(InvalidRange(period.key))
							}
							$inner = interval
						}
						$ys = $ys.append($inner.low).append($inner.high)
					}
				}
			}
		}
		Frame.unique($keys)?
		match props.limits {
			NoLimits => {}
			Control(range) => {
				if !(range.low < range.high) {
					return Err(InvalidRange("control"))
				}
				$ys = $ys.append(range.low).append(range.high)
			}
		}
		time = Frame.domain($xs, "timeline")?
		values = Frame.domain($ys, "values")?
		for window in props.windows {
			if !(window.start < window.end and window.start >= time.low and window.end <= time.high) {
				return Err(InvalidRange(window.label))
			}
		}
		for event in props.events {
			if !(event.x >= time.low and event.x <= time.high) {
				return Err(InvalidRange(event.label))
			}
		}
		x = { low: time.low, high: time.high, start: 62.0.F32, end: frame.width - 20 }
		top_pad = 60.0.F32
		slot = (frame.height - top_pad) / props.panels.len().to_f32()
		if slot < 65 {
			return Err(InvalidSize)
		}
		kind = if (props.bands == Confidence) "confidence" else "prediction"
		headers = props.levels.map(|level| "${Frame.percent(frame, level)} ${kind}")
		description = if $has_forecast {
			if headers.is_empty() {
				"${props.unit} · Solid actuals and dashed forecasts"
			} else {
				"${props.unit} · Solid actuals and dashed forecasts · ${Str.join_with(headers, ", ")}"
			}
		} else {
			"${props.unit} · Observed values"
		}
		var $rows = []
		var $marks = Frame.x_labels(frame, { scale: x, y: frame.height - 10 })
		var $panel_index = 0.U64
		for panel in props.panels {
			high = $panel_index.to_f32() * slot + top_pad
			low = high + slot - 46
			y = { low: values.low, high: values.high, start: low, end: high }
			$marks = $marks.concat(Frame.y_labels(frame, y))
				.append(Frame.text("${panel.label} · ${props.unit}", { x: x.start, y: high - 18, align: Start }))
			var $header_spans = []
			for window in props.windows {
				start = Frame.project(x, window.start)
				stop = Frame.project(x, window.end)
				if stop > start {
					$marks = $marks.append(Viz.Mark.{ shape: Polygon([Viz.Point.{ x: start, y: high }, Viz.Point.{ x: stop, y: high }, Viz.Point.{ x: stop, y: low }, Viz.Point.{ x: start, y: low }]), token: "@viz.axis*0.10" })
					if $panel_index == 0 {
						fitted = Viz.fit_label(window.label, stop - start, 12)
						center = (start + stop) * 0.5
						half = Viz.measure(fitted, 12) * 0.5 + 4
						$header_spans = $header_spans.append({ left: center - half, right: center + half })
						$marks = $marks.append(Frame.text(fitted, { x: center, y: 16, align: Mid }))
					}
				}
			}
			for event in props.events {
				at = Frame.project(x, event.x)
				$marks = $marks.append(Frame.rule({ x1: at, y1: high, x2: at, y2: low }))
				if $panel_index == 0 {
					half = Viz.measure(event.label, 12) * 0.5 + 4
					left = at - half
					right = at + half
					collides = $header_spans.any(|span| left < span.right and right > span.left)
					header_y = if (collides) 30.0.F32 else 16.0.F32
					$header_spans = $header_spans.append({ left, right })
					$marks = $marks.append(Frame.text(event.label, { x: at, y: header_y, align: Mid }))
				}
			}
			match props.limits {
				Control(range) => {
					for limit in [range.low, range.high] {
						at = Frame.project(y, limit)
						$marks = $marks.append(Viz.Mark.{ shape: Line([Viz.Point.{ x: x.start, y: at }, Viz.Point.{ x: x.end, y: at }]), dash: [2, 4], token: "@viz.negative" })
					}
				}
				NoLimits => {}
			}
			plot = { x, y, panel: panel.key, token: Frame.colour($panel_index), forecast: Bool.False }
			var $run = []
			var $forecast = Bool.False
			var $last = NoEnd
			for period in panel.periods {
				info = match period.value {
					Observed(amount) => { phase: "Actual", value: Value(amount), future: Bool.False, intervals: [] }
					Forecast(point) => { phase: "Forecast", value: Value(point.estimate), future: Bool.True, intervals: point.intervals }
					Missing(reason) => { phase: "Missing", value: Unavailable(reason), future: Bool.False, intervals: [] }
					Suppressed => { phase: "Suppressed", value: Unavailable("—"), future: Bool.False, intervals: [] }
				}
				display = match info.value {
					Unavailable(reason) => {
						$marks = $marks.concat(draw_run($run, { ..plot, forecast: $forecast }))
						$run = []
						$last = NoEnd
						reason
					}
					Value(amount) => {
						txt = Frame.number(frame, amount)
						if info.future and !$forecast {
							$marks = $marks.concat(draw_run($run, { ..plot, forecast: Bool.False }))
							$run = []
							$forecast = Bool.True
						}
						point = { key: period.key, label: "${period.label} · ${txt}", x: Frame.project(x, period.x), value: amount, intervals: info.intervals }
						if info.future and $run.is_empty() {
							match $last {
								End(prior) => {
									# Share the line's endpoint with the actual run without installing a second pick.
									$run = $run.append({ ..prior, key: "", intervals: props.levels.map(|_| { low: prior.value, high: prior.value }) })
								}
								NoEnd => {}
							}
						}
						$run = $run.append(point)
						$last = End(point)
						txt
					}
				}
				ranges = props.levels.map_with_index(
					|_, i| match info.intervals.get(i) {
						Ok(span) => "${Frame.number(frame, span.low)} … ${Frame.number(frame, span.high)}"
						Err(_) => "—"
					},
				)
				$rows = $rows.append(Viz.Row.{ key: period.key, label: period.label, cells: [panel.label, info.phase, display].concat(ranges) })
			}
			$marks = $marks.concat(draw_run($run, { ..plot, forecast: $forecast }))
			$panel_index = $panel_index + 1
		}
		Ok(Frame.finish(frame, { description, marks: $marks, columns: ["Series", "Kind", props.unit].concat(headers), rows: $rows }))
	}
}

Vertex : { key : Str, label : Str, x : F32, value : F64, intervals : List(PlotTrend.Interval) }

Axes : { x : Frame.Scale, y : Frame.Scale, panel : Str, token : Str, forecast : Bool }

## Keep both extrema from each occupied horizontal DIP, plus every interval's outer envelope.
compress : List(Vertex) -> List(Vertex)
compress = |run| {
	var $out = []
	var $i = 0.U64
	while $i < run.len() {
		start = run.get($i) ?? crash "compress: start belongs to the current run"
		bin = start.x.round_to_i64_try()
		var $min = start
		var $max = start
		var $bounds = start.intervals
		$i = $i + 1
		while $i < run.len() and run.get($i).map_ok(|pt| pt.x.round_to_i64_try()) == Ok(bin) {
			sample = run.get($i) ?? crash "compress: sample belongs to the current run"
			if sample.value < $min.value {
				$min = sample
			}
			if sample.value > $max.value {
				$max = sample
			}
			$bounds = $bounds.map_with_index(
				|span, index| {
					other = sample.intervals.get(index) ?? crash "compress: validated interval count"
					{ low: span.low.min(other.low), high: span.high.max(other.high) }
				},
			)
			$i = $i + 1
		}
		if $min.x <= $max.x {
			$out = $out.append({ ..$min, intervals: $bounds })
			if $min.key != $max.key {
				$out = $out.append({ ..$max, intervals: $bounds })
			}
		} else {
			$out = $out.append({ ..$max, intervals: $bounds }).append({ ..$min, intervals: $bounds })
		}
	}
	$out
}

draw_run : List(Vertex), Axes -> List(Viz.Mark)
draw_run = |source, plot| {
	if source.is_empty() {
		return []
	}
	dense = source.len().to_f32() > plot.x.end - plot.x.start
	run = if (dense) compress(source) else source
	var $marks = []
	var $band = run.first().map_ok(|p| p.intervals.len()) ?? 0
	while $band > 0 {
		$band = $band - 1
		var $upper = []
		var $lower = []
		for vertex in run {
			interval = vertex.intervals.get($band) ?? crash "draw_run: validated interval count"
			$upper = $upper.append(Viz.Point.{ x: vertex.x, y: Frame.project(plot.y, interval.high) })
			$lower = $lower.append(Viz.Point.{ x: vertex.x, y: Frame.project(plot.y, interval.low) })
		}
		if run.len() > 1 {
			$marks = $marks.append(Viz.Mark.{ shape: Polygon($upper.concat(Frame.reversed($lower))), token: "${plot.token}*0.22" })
		} else {
			$marks = $marks.append(Viz.Mark.{ shape: Line($upper.concat($lower)), stroke: 2, token: plot.token })
		}
	}
	if run.len() > 1 {
		path = run.map(|p| Viz.Point.{ x: p.x, y: Frame.project(plot.y, p.value) })
		line = Viz.Mark.{ shape: Line(path), token: plot.token, dash: if (plot.forecast) [6, 4] else [], stroke: 2 }
		if dense {
			first = source.first() ?? crash "nonempty run"
			last = source.last() ?? crash "nonempty run"
			phase = if (plot.forecast) "Forecast" else "Actual"
			$marks = $marks.append({ ..line, key: plot.panel, query: Str.inspect((phase, first.key, last.key)), label: "${phase} · ${first.label} to ${last.label}" })
		} else {
			$marks = $marks.append(line)
		}
	}
	if !dense or run.len() == 1 {
		for p in run.keep_if(|p| !p.key.is_empty()) {
			$marks = $marks.append(Viz.Mark.{ key: p.key, label: p.label, series: plot.panel, token: plot.token, shape: Dot({ x: p.x, y: Frame.project(plot.y, p.value), r: 3 }) })
		}
	}
	$marks
}

## No segment crosses an unobserved period, and all rows remain inspectable.
expect {
	match PlotTrend.trend({
		frame: { title: "Sales" },
		unit: "Orders",
		panels: [
			{
				key: "s",
				label: "South",
				periods: [
					{ key: "a", label: "Jan", x: 1, value: Observed(4) },
					{ key: "b", label: "Feb", x: 2, value: Missing("audit") },
					{ key: "c", label: "Mar", x: 3, value: Forecast({ estimate: 3, intervals: [] }) },
				],
			},
		],
	}) {
		Err(_) => Bool.False
		Ok(p) => p.rows.len() == 3 and !p.marks.any(
			|m| match m.shape {
				Line(_) => Bool.True
				_ => Bool.False
			},
		)
	}
}

## Nested intervals must grow with confidence level.
expect PlotTrend.trend({ frame: { title: "Range" }, unit: "ms", levels: [0.5, 0.9], panels: [{ key: "x", label: "Latency", periods: [{ key: "a", label: "A", x: 1, value: Forecast({ estimate: 2, intervals: [{ low: 1, high: 5 }, { low: 0, high: 4 }] }) }] }] }) == Err(InvalidRange("a"))

## Horizontal aggregation keeps low and high estimates and envelopes even when the middle observation is widest.
expect {
	a : Vertex
	a = { key: "a", label: "A", x: 10, value: 2, intervals: [{ low: 1, high: 3 }] }
	b = { ..a, key: "b", x: 10.1, value: 3, intervals: [{ low: 0, high: 9 }] }
	c = { ..a, key: "c", x: 10.2, value: 5, intervals: [{ low: 4, high: 6 }] }
	result = compress([a, b, c])
	result.map(|pt| pt.value) == [2, 5] and result.all(|p| p.intervals == [{ low: 0, high: 9 }])
}

## Shared axes retain both panel keys, control limits, a date window and a dashed forecast.
expect {
	p : PlotTrend.TrendProps
	p = {
		frame: { title: "Duration" },
		unit: "Minutes",
		limits: Control({ low: 0, high: 10 }),
		bands: Confidence,
		levels: [0.9],
		events: [{ label: "Policy", x: 1.5 }],
		windows: [{ label: "Review", start: 1.0, end: 1.5 }],
		panels: [
			{ key: "s", label: "South", periods: [{ key: "a", label: "Jan", x: 1, value: Observed(2) }, { key: "b", label: "Feb", x: 2, value: Forecast({ estimate: 4, intervals: [{ low: 3, high: 6 }] }) }] },
			{ key: "n", label: "North", periods: [{ key: "d", label: "Feb", x: 2, value: Observed(3) }] },
		],
	}
	match PlotTrend.trend(p) {
		Ok(plan) => plan.rows.len() == 3 and plan.marks.keep_if(|m| m.key == "a").len() == 1 and plan.marks.any(|m| m.dash == [6, 4]) and plan.columns.last() == Ok("90.0% confidence")
		Err(_) => Bool.False
	}
}

## A dense segment remains selectable as a bounded group even when dots are omitted.
expect {
	a : Vertex
	a = { x: 10.0, key: "q1", label: "Q1", value: 4, intervals: [] }
	axis = { low: 0.0.F64, high: 10.0.F64, start: 10.0.F32, end: 12.0.F32 }
	run = draw_run([a, { ..a, x: 11, key: "q2" }, { ..a, x: 12, key: "q3", label: "Q3" }], { x: axis, y: axis, panel: "earnings", token: "@viz.1", forecast: Bool.False })
	run.len() == 1 and run.any(|m| m.key == "earnings" and m.query.contains("q1") and m.query.contains("q3"))
}

## Non-overlapping event and window headers share one baseline and panel titles align over the plot.
expect {
	match PlotTrend.trend({
		frame: { title: "Delivery", width: 680, height: 320 },
		unit: "Minutes",
		events: [{ label: "Pilot", x: 4 }],
		windows: [{ label: "Forecast", start: 6, end: 9 }],
		panels: [
			{ key: "c", label: "Central", periods: [{ key: "c1", label: "W1", x: 1, value: Observed(40) }, { key: "c9", label: "W9", x: 9, value: Forecast({ estimate: 37, intervals: [] }) }] },
			{ key: "s", label: "South", periods: [{ key: "s1", label: "W1", x: 1, value: Observed(50) }, { key: "s9", label: "W9", x: 9, value: Forecast({ estimate: 47, intervals: [] }) }] },
		],
	}) {
		Ok(plan) => {
			pilot_y = plan.marks.find_first(
				|m| match m.shape {
					Text(t) => t.text == "Pilot"
					_ => Bool.False
				},
			).map_ok(
				|m| match m.shape {
					Text(t) => t.y
					_ => 0.0
				},
			)
			forecast_y = plan.marks.find_first(
				|m| match m.shape {
					Text(t) => t.text == "Forecast"
					_ => Bool.False
				},
			).map_ok(
				|m| match m.shape {
					Text(t) => t.y
					_ => 0.0
				},
			)
			title_x = plan.marks.find_first(
				|m| match m.shape {
					Text(t) => t.text == "Central · Minutes"
					_ => Bool.False
				},
			).map_ok(
				|m| match m.shape {
					Text(t) => t.x
					_ => 0.0
				},
			)
			pilot_y == Ok(16.0) and forecast_y == Ok(16.0) and title_x == Ok(62.0)
		}
		Err(_) => Bool.False
	}
}
