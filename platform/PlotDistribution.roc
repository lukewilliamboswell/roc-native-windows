import Format
import Radix
import PlotFrame as Frame
import Viz

## Empirical distributions retain the observed values and identities in table order.
PlotDistribution := [].{
	Observation : { key : Str, value : F64 }
	Sample : { key : Str, label : Str, observations : List(Observation) }
	SampleProps := {
		frame : Frame.Frame,
		samples : List(Sample),
		bandwidth : [Adaptive, Fixed(F64)] ?? Adaptive,
	}

	## A symmetric compact-kernel density with a median marker.
	violin : SampleProps -> Try(Viz.Plan, Frame.Error)
	violin = |props| samples(props, Density)

	## Stable staggered points show individual measurements.
	strip : SampleProps -> Try(Viz.Plan, Frame.Error)
	strip = |props| samples(props, Strip)

	## Reuse lanes as marks clear the horizontal gap. Restart at the center after each cluster.
	beeswarm : SampleProps -> Try(Viz.Plan, Frame.Error)
	beeswarm = |props| samples(props, Swarm)

	EmpiricalProps := { frame : Frame.Frame, sample : Sample }

	## A right-continuous empirical distribution step function.
	cumulative : EmpiricalProps -> Try(Viz.Plan, Frame.Error)
	cumulative = |props| empirical(props, Cumulative)

	## Inverse empirical distribution. Each observation gets one equal probability interval.
	quantile : EmpiricalProps -> Try(Viz.Plan, Frame.Error)
	quantile = |props| empirical(props, Quantile)

	CalendarDay : { key : Str, unix_day : I64, value : [Value(F64), Missing(Str), Suppressed] }
	CalendarProps := {
		frame : Frame.Frame,
		days : List(CalendarDay),
		week_start : [Monday, Sunday] ?? Monday,
	}

	## A calendar grid of UTC days. Every week has seven rows, including missing dates.
	calendar : CalendarProps -> Try(Viz.Plan, Frame.Error)
	calendar = |props| {
		frame = props.frame
		Frame.validate(frame, props.days.map(|d| d.key))?
		var $values = []
		var $previous = -719163.I64
		for day in props.days {
			if day.unix_day <= $previous {
				return Err(InvalidOrder(day.key))
			}
			if day.unix_day > 2932896 {
				return Err(InvalidRange(day.key))
			}
			match day.value {
				Value(value) => {
					$values = $values.append(value)
				}
				_ => {}
			}
			$previous = day.unix_day
		}
		bounds = if $values.is_empty() {
			{ low: 0.0.F64, high: 0.0.F64 }
		} else {
			Frame.domain($values, "days")?
		}
		sunday = props.week_start == Sunday
		labels = if (sunday) ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"] else ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
		oldest = (props.days.first() ? |_| EmptyData).unix_day
		day_offset = if (sunday) 719163 else 719162
		start = oldest - ((oldest + day_offset) % 7)
		weeks = (($previous - start) // 7) + 1
		width = (frame.width - 54) / weeks.to_f32()
		height = (frame.height - 42) / 7
		var $rows = []
		var $marks = []
		for idx in 0.U64..<7 {
			$marks = $marks.append(Frame.text(labels.get(idx) ?? crash "calendar: week requires 7 labels", { x: 6, y: 18 + (0.5 + idx.to_f32()) * height, align: Start }))
		}
		for day in props.days {
			i = day.unix_day - start
			rect = Viz.Rect.{ x: 46 + (i // 7).to_f32() * width, y: 18 + (i % 7).to_f32() * height, w: width * 0.95, h: height * 0.95 }
			date = Format.date_iso(day.unix_day * 86400000, {})
			cell = match day.value {
				Missing(reason) => { label: "No data · ${reason}", token: "@viz.gridline", symbol: "?" }
				Suppressed => { label: "Suppressed", token: "@map.land", symbol: "×" }
				Value(value) => {
					rank = Frame.project({ low: bounds.low, high: bounds.high, start: 1, end: 5 }, value).round_to_i64_try() ?? 3
					display = Frame.number(frame, value)
					{ label: display, token: "@viz.seq.${rank.to_str()}", symbol: display }
				}
			}
			if width >= 60 and i % 7 == 0 {
				$marks = $marks.append(Frame.text(date, { x: rect.x + width * 0.5, y: 9, align: Mid }))
			}
			$marks = $marks.append(Viz.Mark.{ key: day.key, label: "${date} · ${cell.label}", shape: Box(rect), token: cell.token })
			if width >= 20 and height >= 16 {
				$marks = $marks.append(Frame.text(Viz.fit_label(cell.symbol, rect.w - 2, 12), { x: rect.x + rect.w * 0.5, y: rect.y + rect.h * 0.5, align: Mid }))
			}
			$rows = $rows.append(Viz.Row.{ key: day.key, label: date, cells: [cell.label] })
		}
		caption = if ($values.is_empty()) "No observed values" else "Low ${Frame.number(frame, bounds.low)} · High ${Frame.number(frame, bounds.high)}"
		$marks = $marks.append(Frame.text(caption, { x: 6, y: frame.height - 10, align: Start }))
		Ok(Frame.finish(frame, { description: "UTC calendar · ${caption}", marks: $marks, columns: ["Value"], rows: $rows }))
	}
}

sorted : List(PlotDistribution.Observation) -> List(PlotDistribution.Observation)
sorted = |observations| Radix.order(observations, |obs| Radix.float(obs.value))

empirical : PlotDistribution.EmpiricalProps, [Quantile, Cumulative] -> Try(Viz.Plan, Frame.Error)
empirical = |props, kind| {
	frame = props.frame
	source = props.sample.observations
	Frame.validate(frame, [props.sample.key].concat(source.map(|s| s.key)))?
	bounds = Frame.domain(source.map(|s| s.value), props.sample.key)?
	n = source.len()
	probability = { low: 0.0.F64, high: 1.0.F64 }
	x_domain = if (kind == Cumulative) bounds else probability
	y_domain = if (kind == Quantile) bounds else probability
	x = { low: x_domain.low, high: x_domain.high, start: 56.0.F32, end: frame.width - 14 }
	y = { low: y_domain.low, high: y_domain.high, start: frame.height - 31, end: 30.0.F32 }
	var $rows = []
	var $points = []
	var $i = 0.U64
	var $ties = 0.U64
	ordered = sorted(source)
	for sample in ordered {
		p0 = $i.to_f64() / n.to_f64()
		p1 = ($i + 1).to_f64() / n.to_f64()
		if kind == Quantile {
			yy = Frame.project(y, sample.value)
			$points = $points.append(Viz.Point.{ x: Frame.project(x, p0), y: yy }).append(Viz.Point.{ x: Frame.project(x, p1), y: yy })
		} else {
			xx = Frame.project(x, sample.value)
			$points = $points.append(Viz.Point.{ x: xx, y: Frame.project(y, p0) }).append(Viz.Point.{ x: xx, y: Frame.project(y, p1) })
		}
		if $ties <= $i {
			$ties = $i + 1
			while $ties < n and ordered.get($ties).map_ok(|s| s.value) == Ok(sample.value) {
				$ties = $ties + 1
			}
		}
		cumulative = Frame.percent(frame, $ties.to_f64() / n.to_f64())
		$rows = $rows.append(Viz.Row.{ key: sample.key, label: sample.key, cells: [Frame.number(frame, sample.value), cumulative] })
		$i = $i + 1
	}
	estimator = if (kind == Cumulative) "Empirical CDF" else "Empirical quantiles"
	description = "${props.sample.label} · ${estimator} · n = ${n.to_str()}"
	marks = Frame.x_labels(frame, { scale: x, y: frame.height - 12 }).concat(Frame.y_labels(frame, y))
		.append(Frame.text(description, { x: 6, y: 10, align: Start }))
		.append(Viz.Mark.{ key: props.sample.key, label: description, shape: Line($points), stroke: 2, query: "empirical" })
	Ok(Frame.finish(frame, { description, marks, columns: ["Value", "At or below"], rows: $rows }))
}

samples : PlotDistribution.SampleProps, [Density, Strip, Swarm] -> Try(Viz.Plan, Frame.Error)
samples = |props, mode| {
	frame = props.frame
	Frame.validate(frame, props.samples.map(|s| s.key))?
	var $values = []
	var $keys = []
	for sample in props.samples {
		if sample.observations.is_empty() {
			return Err(InvalidCount(sample.key))
		}
		for obs in sample.observations {
			$values = $values.append(obs.value)
			$keys = $keys.append(obs.key)
		}
	}
	Frame.unique(props.samples.map(|s| s.key).concat($keys))?
	bounds = Frame.domain($values, "sample")?
	axis = { low: bounds.low, high: bounds.high, start: frame.width * 0.25, end: frame.width - 18 }
	slot = (frame.height - 28) / props.samples.len().to_f32()
	var $marks = Frame.x_labels(frame, { scale: axis, y: frame.height - 12 })
	var $rows = []
	var $issues = []
	var $y = slot * 0.5
	var $group = 0.U64
	for sample in props.samples {
		n = sample.observations.len()
		ordered = sorted(sample.observations)
		label = "${sample.label} · n=${n.to_str()}"
		$marks = $marks.append(Frame.text(Viz.fit_label(label, axis.start - 14, 12), { x: 5, y: $y, align: Start }))
		token = Frame.colour($group)
		for obs in ordered {
			$rows = $rows.append(Viz.Row.{ key: obs.key, label: sample.label, cells: [obs.key, Frame.number(frame, obs.value)] })
		}
		if mode == Density {
			layout = density(ordered, { width: slot * 0.4, baseline: $y, axis, bandwidth: props.bandwidth, key: sample.key })?
			if !layout.points.is_empty() {
				$marks = $marks.append(Viz.Mark.{ shape: Polygon(layout.points), token: "${token}*0.5", key: sample.key, label, query: "density" })
			}
			$marks = $marks.append(Viz.Mark.{ shape: Dot({ x: layout.center, y: $y, r: (slot * 0.25).min(4) }), token, key: sample.key, label, part: "median" })
		} else {
			# Sorted x positions form a queue. Each lane enters and leaves
			# the active interval once per displayed observation.
			var $placed = []
			var $first = 0.U64
			var $available = []
			var $next = 0.U64
			var $hidden = 0.U64
			var $idx = 0.U64
			for obs in ordered {
				px = Frame.project(axis, obs.value)
				var $lane = 0.U64
				if mode == Swarm {
					while $first < $placed.len() {
						occupied = $placed.get($first) ?? crash "active lane in queue"
						if occupied.x > px - 7 {
							break
						}
						$available = $available.append(occupied.lane)
						$first = $first + 1
					}
					if $first == $placed.len() {
						$next = 0
						$available = []
					}
					$lane = $available.last() ?? $next
				} else {
					$lane = ($idx * 3) % 7
				}
				dy = (($lane + 1) // 2).to_f32() * 7 * (if ($lane % 2 == 0) 1.0.F32 else -1.0.F32)
				if mode == Swarm and dy.abs() + 3 > slot * 0.5 {
					$hidden = $hidden + 1
				} else {
					if mode == Swarm {
						if $available.is_empty() {
							$next = $next + 1
						} else {
							$available = $available.drop_last(1)
						}
						$placed = $placed.append({ lane: $lane, x: px })
					}
					y = $y + if (mode == Swarm) dy else dy.max(-slot * 0.42).min(slot * 0.42)
					$marks = $marks.append(Viz.Mark.{ shape: Dot({ x: px, y, r: 3 }), token, key: obs.key, series: sample.key, label: "${sample.label} · ${Frame.number(frame, obs.value)}" })
				}
				$idx = $idx + 1
			}
			if $hidden > 0 {
				$issues = $issues.append(Viz.Issue.{ key: sample.key, code: "swarm-density", message: "Increase height to reveal crowded observations. All values remain in the table." })
			}
		}
		$group = $group + 1
		$y = $y + slot
	}
	description = match mode {
		Density => "Epanechnikov kernel, scaled within each sample. Dots mark medians."
		Strip => "Staggered observations. Horizontal position encodes value."
		Swarm => "Packed observations. Horizontal position encodes value."
	}
	plan = Frame.finish(frame, { description, marks: $marks, columns: ["Observation", "Value"], rows: $rows })
	Ok({ ..plan, issues: $issues })
}

## Evaluate a compact kernel at 65 evenly spaced points over the sample extent.
density : List(PlotDistribution.Observation), { width : F32, baseline : F32, axis : Frame.Scale, bandwidth : [Adaptive, Fixed(F64)], key : Str } -> Try({ points : List(Viz.Point), center : F32 }, Frame.Error)
density = |ordered, p| {
	first = (ordered.first() ? |_| EmptyData).value
	last = (ordered.last() ? |_| EmptyData).value
	n = ordered.len()
	lo = (ordered.get((n - 1) // 2) ? |_| EmptyData).value
	hi = (ordered.get(n // 2) ? |_| EmptyData).value
	center = Frame.project(p.axis, lo * 0.5 + hi * 0.5)
	bandwidth = match p.bandwidth {
		Fixed(b) => {
			if b <= 0 or !b.is_finite() {
				return Err(InvalidRange(p.key))
			}
			b
		}
		Adaptive => (last - first) / (n.to_f64().sqrt().max(3).min(48))
	}
	if first == last {
		return Ok({ points: [], center })
	}
	if !bandwidth.is_finite() or bandwidth <= 0 {
		return Err(InvalidRange(p.key))
	}
	var $top = []
	var $peak = 0.0.F64
	for i in 0.U64..<65 {
		t = i.to_f64() / 64.0
		x = first * (1.0 - t) + last * t
		var $weight = 0.0.F64
		for obs in ordered {
			u = (obs.value - x) / bandwidth
			if u.abs() < 1 {
				$weight = $weight + 1 - u * u
			}
		}
		$peak = $peak.max($weight)
		$top = $top.append({ x: Frame.project(p.axis, x), weight: $weight })
	}
	points = $top.map(|s| Viz.Point.{ x: s.x, y: p.baseline - p.width * (s.weight / $peak).to_f32_wrap() })
		.concat(Frame.reversed($top).map(|s| Viz.Point.{ x: s.x, y: p.baseline + p.width * (s.weight / $peak).to_f32_wrap() }))
	Ok({ points, center })
}

## Equal observations have the same cumulative share.
expect PlotDistribution.cumulative({ frame: { title: "Latency" }, sample: { key: "edge", label: "POP", observations: [{ key: "a", value: 4 }, { key: "b", value: 4 }] } }).map_ok(|p| p.rows.map(|r| r.cells)) == Ok([["4", "100.0%"], ["4", "100.0%"]])

## The median remains defined when a kernel would have zero width.
expect PlotDistribution.violin({ frame: { title: "Check" }, samples: [{ key: "g", label: "Group", observations: [{ key: "a", value: 1 }] }] }).map_ok(|p| p.rows.len()) == Ok(1)

## A packed sample keeps hidden observations in the table.
expect {
	grouped : PlotDistribution.Sample
	grouped = { key: "g", label: "Group", observations: [{ key: "a", value: 1 }, { key: "b", value: 1 }, { key: "c", value: 1 }, { key: "d", value: 1 }, { key: "e", value: 1 }] }
	PlotDistribution.beeswarm({ frame: { title: "Ties" }, samples: [grouped] }).map_ok(|p| p.rows.len()) == Ok(5)
}

## A grouping key cannot mask the details of an individual observation.
expect {
	sample : PlotDistribution.Sample
	sample = { key: "parcel", label: "Shipments", observations: [{ key: "parcel", value: 3 }] }
	PlotDistribution.violin({ frame: { title: "Shipments" }, samples: [sample] }) == Err(DuplicateKey("parcel")) and PlotDistribution.cumulative({ frame: { title: "Shipments" }, sample }) == Err(DuplicateKey("parcel"))
}

## The UTC calendar crosses the epoch without missing the first day.
expect PlotDistribution.calendar({ frame: { title: "Close" }, days: [{ key: "a", unix_day: -1, value: Suppressed }, { key: "b", unix_day: 0, value: Value(0) }] }).map_ok(|p| p.rows.map(|r| r.label)) == Ok(["1969-12-31", "1970-01-01"])

## A non-constant kernel produces a closed silhouette with two finite ordinates per sample position.
expect {
	sample : PlotDistribution.Sample
	sample = { key: "a", label: "Test", observations: [{ key: "1", value: 1 }, { key: "2", value: 2 }, { key: "3", value: 4 }] }
	match PlotDistribution.violin({ frame: { title: "Density" }, samples: [sample] }) {
		Ok(plan) => plan.marks.any(
			|m| match m.shape {
				Polygon(points) => points.len() == 130 and points.all(|p| p.x.is_finite() and p.y.is_finite())
				_ => Bool.False
			},
		)
		Err(_) => Bool.False
	}
}
