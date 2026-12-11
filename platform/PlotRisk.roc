import PlotFrame as Frame
import Viz

## Compare one variable at a time and show ranges in data units.
PlotRisk := [].{
	Scenario : { key : Str, label : Str, low_case : F64, high_case : F64 }
	SensitivityProps := {
		frame : Frame.Frame,
		baseline : F64,
		scenarios : List(Scenario),
	}

	## Rank by absolute swing without swapping the meaning of the input endpoints.
	tornado : SensitivityProps -> Try(Viz.Plan, Frame.Error)
	tornado = |props| compare_cases(props, ByImpact)

	## Keep input order when the scenario order itself carries information.
	scenario_ranges : SensitivityProps -> Try(Viz.Plan, Frame.Error)
	scenario_ranges = |props| compare_cases(props, AsProvided)

	ForestProps := {
		frame : Frame.Frame,
		reference : F64,
		studies : List({ key : Str, label : Str, n : U64, estimate : F64, low : F64, high : F64 }),
		level : F64 ?? 0.95,
		estimator : Str,
	}

	## Show study estimates and two-sided confidence intervals. Marker area encodes sample size.
	forest : ForestProps -> Try(Viz.Plan, Frame.Error)
	forest = |props| {
		frame = props.frame
		Frame.validate(frame, props.studies.map(|s| s.key))?
		if !(props.level > 0 and props.level < 1) or props.estimator.is_empty() {
			return Err(InvalidRange("confidence"))
		}
		var $values = [props.reference]
		var $max_n = 0.U64
		for row in props.studies {
			if row.n == 0 {
				return Err(InvalidCount(row.key))
			}
			if !(row.low <= row.estimate and row.estimate <= row.high) {
				return Err(InvalidRange(row.key))
			}
			$values = $values.append(row.low).append(row.high)
			$max_n = $max_n.max(row.n)
		}
		bounds = Frame.domain($values, "studies")?
		axis = { low: bounds.low, high: bounds.high, start: frame.width * 0.34, end: frame.width - 18 }
		ref = Frame.project(axis, props.reference)
		step = (frame.height - 54) / props.studies.len().to_f32()
		var $marks = Frame.x_labels(frame, { scale: axis, y: frame.height - 13 }).append(Frame.rule({ x1: ref, y1: 24, x2: ref, y2: frame.height - 28 }))
		caption = "${props.estimator} · ${Frame.percent(frame, props.level)} confidence interval"
		$marks = $marks.append(Frame.text(caption, { x: 6, y: 12, align: Start }))
		var $rows = []
		var $y = 25 + step * 0.5
		for row in props.studies {
			lo = Frame.project(axis, row.low)
			hi = Frame.project(axis, row.high)
			center = Frame.project(axis, row.estimate)
			radius = (row.n.to_f64() / $max_n.to_f64()).sqrt().to_f32_wrap() * (step * 0.4).min(10)
			low = Frame.number(frame, row.low)
			high = Frame.number(frame, row.high)
			estimate = Frame.number(frame, row.estimate)
			label = "${row.label} · ${estimate} [${low}, ${high}] · n = ${row.n.to_str()}"
			$marks = $marks.append(Frame.text(Viz.fit_label(row.label, axis.start - 16, 12), { x: 6, y: $y, align: Start }))
				.append(Frame.rule({ x1: lo, y1: $y, x2: hi, y2: $y }))
				.append(Viz.Mark.{ shape: Dot({ x: center, y: $y, r: radius }), key: row.key, label })
			$rows = $rows.append(Viz.Row.{ key: row.key, label: row.label, cells: [estimate, low, high, row.n.to_str()] })
			$y = $y + step
		}
		Ok(Frame.finish(frame, { description: caption, marks: $marks, columns: [props.estimator, "Lower", "Upper", "Sample size"], rows: $rows }))
	}

	BreakEvenProps := {
		frame : Frame.Frame,
		fixed_cost : F64,
		unit_cost : F64,
		unit_price : F64,
		capacity : F64,
	}

	## Intersection of total cost and sales over the available production capacity.
	break_even : BreakEvenProps -> Try(Viz.Plan, Frame.Error)
	break_even = |props| {
		frame = props.frame
		Frame.validate(frame, ["cost", "sales", "balance"])?
		if !(props.fixed_cost >= 0 and props.capacity > 0 and props.unit_cost >= 0 and props.unit_price >= 0) {
			return Err(InvalidRange("costs"))
		}
		end_cost = props.fixed_cost + props.capacity * props.unit_cost
		sales = props.capacity * props.unit_price
		bounds = Frame.domain([0.0, end_cost, sales, props.capacity], "capacity")?
		if props.unit_price <= props.unit_cost {
			return Err(NoIntersection)
		}
		quantity = props.fixed_cost / (props.unit_price - props.unit_cost)
		if quantity > props.capacity or !quantity.is_finite() {
			return Err(NoIntersection)
		}
		revenue = props.unit_price * quantity
		x = { low: 0.0, high: props.capacity, start: 52.0.F32, end: frame.width - 18 }
		y = { low: bounds.low, high: end_cost.max(sales), start: frame.height - 32, end: 36.0.F32 }
		center = { x: Frame.project(x, quantity), y: Frame.project(y, revenue) }
		label = "Break even at ${Frame.number(frame, quantity)} units"
		marks = Frame.y_labels(frame, y).concat(Frame.x_labels(frame, { scale: x, y: frame.height - 12 }))
			.append(Frame.text(label, { x: x.start, y: 12, align: Start }))
			.append(Viz.Mark.{ shape: Line([Viz.Point.{ x: x.start, y: Frame.project(y, props.fixed_cost) }, Viz.Point.{ x: x.end, y: Frame.project(y, end_cost) }]), key: "cost", label: "Costs", dash: [6, 4], token: "@viz.negative" })
			.append(Viz.Mark.{ shape: Line([Viz.Point.{ x: x.start, y: y.start }, Viz.Point.{ x: x.end, y: Frame.project(y, sales) }]), key: "sales", label: "Sales", token: "@viz.positive" })
			.append(Frame.rule({ x1: center.x, y1: center.y, x2: center.x, y2: y.start }))
			.append(Viz.Mark.{ shape: Dot({ x: center.x, y: center.y, r: 5 }), key: "balance", label })
		columns = ["Quantity", "Amount"]
		capacity = Frame.number(frame, props.capacity)
		rows = [
			Viz.Row.{ key: "cost", label: "Costs at capacity", cells: [capacity, Frame.number(frame, end_cost)] },
			Viz.Row.{ key: "sales", label: "Sales at capacity", cells: [capacity, Frame.number(frame, sales)] },
			Viz.Row.{ key: "balance", label: "Break even", cells: [Frame.number(frame, quantity), Frame.number(frame, revenue)] },
		]
		Ok(Frame.finish(frame, { description: "${label}. Costs use a dashed line and sales a solid line.", marks, columns, rows }))
	}

	CandleProps := {
		frame : Frame.Frame,
		periods : List({ key : Str, label : Str, time : I64, open : F64, high : F64, low : F64, close : F64 }),
	}

	## Equal-width trading periods ordered from oldest to newest.
	candles : CandleProps -> Try(Viz.Plan, Frame.Error)
	candles = |props| {
		frame = props.frame
		Frame.validate(frame, props.periods.map(|p| p.key))?
		var $last = 0.I64
		var $values = []
		for p in props.periods {
			if !$values.is_empty() and p.time <= $last {
				return Err(InvalidOrder(p.key))
			}
			if !(p.low <= p.open and p.open <= p.high and p.low <= p.close and p.close <= p.high) {
				return Err(InvalidRange(p.key))
			}
			$values = $values.append(p.low).append(p.high)
			$last = p.time
		}
		bounds = Frame.domain($values, "periods")?
		y = { low: bounds.low, high: bounds.high, start: frame.height - 35, end: 18.0.F32 }
		step = (frame.width - 66) / props.periods.len().to_f32()
		var $marks = Frame.y_labels(frame, y)
		var $rows = []
		var $x = 55 + step * 0.5
		for p in props.periods {
			high = Frame.project(y, p.high)
			low = Frame.project(y, p.low)
			open = Frame.project(y, p.open)
			close = Frame.project(y, p.close)
			values = [p.open, p.high, p.low, p.close].map(|amount| Frame.number(frame, amount))
			width = (step * 0.65).min(28)
			label = "${p.label} · O H L C · ${Str.join_with(values, " / ")}"
			$marks = $marks.append(Frame.rule({ x1: $x, y1: high, x2: $x, y2: low }))
			token = if (p.close < p.open) "@viz.negative" else "@viz.positive"
			$marks = $marks.append(Viz.Mark.{ shape: Box({ x: $x - width * 0.5, y: open.min(close), w: width, h: (close - open).abs().max(1) }), token, key: p.key, label })
			# The right tick is the close, including in High Contrast.
			$marks = $marks.append(Frame.rule({ x1: $x - width * 0.75, y1: open, x2: $x, y2: open })).append(Frame.rule({ x1: $x, y1: close, x2: $x + width * 0.75, y2: close }))
			if step > 60 {
				$marks = $marks.append(Frame.text(Viz.fit_label(p.label, step - 4, 12), { x: $x, y: frame.height - 15, align: Mid }))
			}
			$rows = $rows.append(Viz.Row.{ key: p.key, label: p.label, cells: values })
			$x = $x + step
		}
		Ok(Frame.finish(frame, { description: "Open at left tick, close at right tick", marks: $marks, columns: ["Open", "High", "Low", "Close"], rows: $rows }))
	}
}

compare_cases : PlotRisk.SensitivityProps, [ByImpact, AsProvided] -> Try(Viz.Plan, Frame.Error)
compare_cases = |props, order| {
	frame = props.frame
	Frame.validate(frame, props.scenarios.map(|row| row.key))?
	var $values = [props.baseline]
	for row in props.scenarios {
		if !(row.high_case - row.low_case).is_finite() {
			return Err(NonFinite(row.key))
		}
		$values = $values.append(row.low_case).append(row.high_case)
	}
	bounds = Frame.domain($values, "baseline")?
	sorted = when_ordered(props.scenarios, order)
	axis = { low: bounds.low, high: bounds.high, start: frame.width * 0.32, end: frame.width - 16 }
	origin = Frame.project(axis, props.baseline)
	step = (frame.height - 54) / sorted.len().to_f32()
	h = (step * 0.31).min(16)
	var $marks = Frame.x_labels(frame, { scale: axis, y: frame.height - 14 })
		.append(Frame.rule({ x1: origin, y1: 26, x2: origin, y2: frame.height - 28 }))
		.append(Frame.text("Baseline ${Frame.number(frame, props.baseline)} · Low / high case", { x: 8, y: 12, align: Start }))
	var $rows = []
	var $y = 25 + step * 0.5
	for row in sorted {
		result_low = Frame.number(frame, row.low_case)
		result_high = Frame.number(frame, row.high_case)
		$marks = $marks.append(Frame.text(Viz.fit_label(row.label, axis.start - 16, 12), { x: 6, y: $y, align: Start }))
		for endpoint in [{ amount: row.low_case, part: "Low", token: "@viz.1", top: $y - h - 1 }, { amount: row.high_case, part: "High", token: "@viz.2", top: $y + 1 }] {
			x = Frame.project(axis, endpoint.amount)
			label = "${row.label} · ${endpoint.part} · ${Frame.number(frame, endpoint.amount)}"
			$marks = $marks.append(Viz.Mark.{ key: row.key, label, part: endpoint.part, token: endpoint.token, shape: Box({ x: x.min(origin), y: endpoint.top, w: (origin - x).abs().max(1), h }) })
		}
		$rows = $rows.append(Viz.Row.{ key: row.key, label: row.label, cells: [result_low, result_high, Frame.number(frame, (row.high_case - row.low_case).abs())] })
		$y = $y + step
	}
	Ok(Frame.finish(frame, { description: "Change one input per row. Top bar shows low input, bottom bar high input.", marks: $marks, columns: ["Low case", "High case", "Swing"], rows: $rows }))
}

when_ordered : List(PlotRisk.Scenario), [ByImpact, AsProvided] -> List(PlotRisk.Scenario)
when_ordered = |rows, order| match order {
	AsProvided => rows
	ByImpact => rows.sort_with(
		|a, b| {
			left = (a.high_case - a.low_case).abs()
			right = (b.high_case - b.low_case).abs()
			if (left > right) Before else if (left < right) After else Same
		},
	)
}

## Decreasing models keep their endpoint order after sensitivity ranking.
expect {
	match PlotRisk.tornado({ frame: { title: "NPV" }, baseline: 10, scenarios: [{ key: "a", label: "Price", low_case: 8, high_case: 12 }, { key: "b", label: "Cost", low_case: 17, high_case: 3 }] }) {
		Ok(plan) => plan.rows.first().map_ok(|row| row.cells) == Ok(["17", "3", "14"])
		Err(_) => Bool.False
	}
}

## The contribution margin must repay fixed cost by capacity.
expect {
	p = PlotRisk.BreakEvenProps.{ frame: { title: "Tickets" }, fixed_cost: 100, unit_price: 8, unit_cost: 6, capacity: 50 }
	PlotRisk.break_even({ ..p, capacity: 49 }) == Err(NoIntersection) and PlotRisk.break_even(p).map_ok(|plan| plan.rows.last().map_ok(|r| r.cells)) == Ok(Ok(["50", "400"]))
}

## Reject impossible low and high quotes.
expect PlotRisk.candles({ frame: { title: "Close" }, periods: [{ key: "x", time: 1, label: "May", low: 2, open: 4, close: 7, high: 5 }] }) == Err(InvalidRange("x"))

## A point estimate must belong to its displayed interval.
expect PlotRisk.forest({ frame: { title: "Studies" }, reference: 0, estimator: "Median", studies: [{ key: "x", label: "Trial", n: 60, estimate: 8, low: 5, high: 6 }] }) == Err(InvalidRange("x"))
