import Viz
import PlotFrame
import Format

## Financial comparisons. Compute in business units and project to DIPs last.
Comparisons := [].{
	Error : [InvalidFrame, InvalidKey(Str), DuplicateKey(Str), InvalidNumber(Str), MissingOpening, MissingClosing, UnexpectedStep(Str), Overflow(Str), Mismatch({ key : Str, expected : I64, actual : I64 }), NoRows, InvalidPrecision, InvalidColumns, InvalidRating(Str)]
	Value : [Value(F64), Missing(Str), Suppressed]
	Pair := { key : Str, label : Str, left : Value, right : Value }.{
		is_eq : _
	}
	PairProps := {
		title : Str,
		rows : List(Pair),
		endpoints : { left : Str, right : Str } ?? { left: "Plan", right: "Forecast" },
		order : [LargestGapFirst, InputOrder, HighestFirst] ?? InputOrder,
		width : F32 ?? 640,
		height : F32 ?? 280,
		revision : U64 ?? 0,
		locale : Format.LocaleInfo ?? Format.en_us,
		baseline : [Automatic, IncludeZero] ?? Automatic,
		target : [NoTarget, Target(F64)] ?? NoTarget,
	}
	Step := { key : Str, label : Str, kind : [Opening(I64), Change(I64), Subtotal(I64), Closing(I64)] }.{
		is_eq : _
	}
	BridgeProps := { title : Str, steps : List(Step), decimals : U8 ?? 0, width : F32 ?? 640, height : F32 ?? 280, revision : U64 ?? 0, locale : Format.LocaleInfo ?? Format.en_us }

	## Compare two observations. Empty endpoints stay missing, including in the change column.
	dumbbell : PairProps -> Try(Viz.Plan, Error)
	dumbbell = |props| paired(props, Dots)

	## Two dates on parallel vertical scales with a shared numeric domain.
	slope : PairProps -> Try(Viz.Plan, Error)
	slope = |props| paired(props, Slopes)

	## Draw stems from zero to the second observation.
	lollipop : PairProps -> Try(Viz.Plan, Error)
	lollipop = |props| paired({ ..props, baseline: IncludeZero }, Stems)

	## Compare signed differences with zero, optionally sorted by absolute change.
	variance : PairProps -> Try(Viz.Plan, Error)
	variance = |props| paired({ ..props, baseline: IncludeZero }, Deltas)

	## Bars from zero to the second observation in descending order.
	ranking : PairProps -> Try(Viz.Plan, Error)
	ranking = |props| paired({ ..props, baseline: IncludeZero, order: HighestFirst }, Ranks)

	## Require every declared balance to reconcile in exact minor units.
	bridge : BridgeProps -> Try(Viz.Plan, Error)
	bridge = |p| {
		check(p.width, p.height, p.steps.map(|s| s.key))?
		if p.decimals > 18 {
			return Err(InvalidPrecision)
		}
		steps = reconcile(p.steps)?
		var $lo = 0.I64
		var $hi = 0.I64
		for s in steps {
			$lo = $lo.min(s.start).min(s.end)
			$hi = $hi.max(s.start).max(s.end)
		}
		high = if ($hi == $lo) $hi + 1 else $hi
		scale : PlotFrame.Scale
		scale = { low: $lo.to_f64(), high: high.to_f64(), start: p.height - 54, end: 30 }
		stride = (p.width - 24) / steps.len().to_f32()
		var $marks = [rule(12, PlotFrame.project(scale, 0), p.width - 12, PlotFrame.project(scale, 0))]
		var $rows = []
		var $i = 0.U64
		var $last_y = 0.0.F32
		for s in steps {
			x = 12.0 + ($i.to_f32() + 0.5) * stride
			y = PlotFrame.project(scale, s.end.to_f64())
			start = PlotFrame.project(scale, s.start.to_f64())
			top = y.min(start)
			bottom = y.max(start)
			amount = exact(s.amount, p.decimals, p.locale)
			total = exact(s.end, p.decimals, p.locale)
			$rows = $rows.append(Viz.Row.{ key: s.key, label: s.label, cells: [amount, total] })
			if $i > 0 {
				$marks = $marks.append(Viz.Mark.{ shape: Line([{ x: x - stride * 0.66, y: $last_y }, { x: x - stride * 0.34, y: $last_y }]), stroke: 1, dash: [5, 3], token: "@viz.axis" })
			}
			$last_y = y
			$marks = $marks.append(Viz.Mark.{ shape: Box({ x: x - stride * 0.34, y: top, w: 0.68 * stride, h: (bottom - top).max(1.0) }), key: s.key, label: "${s.label}, ${amount}, balance ${total}", token: if (!s.delta) "@viz.1" else if (s.amount < 0) "@viz.negative" else "@viz.positive" })
			if stride >= 34 {
				$marks = $marks.append(text(Viz.fit_label(s.label, stride - 4, 12), x, p.height - 18, Center))
				$marks = $marks.append(text(Viz.fit_label(amount, stride - 2, 12), x, if (s.delta and s.amount < 0) bottom + 11 else top - 11, Center))
			}
			$i = $i + 1
		}
		Ok(Viz.Plan.{ title: p.title, description: "Opening balance, signed changes and checked totals", width: p.width, height: p.height, revision: p.revision, columns: ["Amount", "Balance"], rows: $rows, marks: $marks, issues: if (stride < 34) [crowded] else [] })
	}
}

crowded : Viz.Issue
crowded = Viz.Issue.{ code: "dense-labels", message: "Some labels are available in the table only." }

check : F32, F32, List(Str) -> Try({}, Comparisons.Error)
check = |width, height, keys| {
	if !width.is_finite() or !height.is_finite() or width < 240 or height < 120 or width > 100000 or height > 100000 {
		return Err(InvalidFrame)
	}
	if keys.is_empty() {
		return Err(NoRows)
	}
	var $seen = Set.empty()
	for k in keys {
		if k.trim().is_empty() {
			return Err(InvalidKey(k))
		}
		if $seen.contains(k) {
			return Err(DuplicateKey(k))
		}
		$seen = $seen.insert(k)
	}
	Ok({})
}

Balance : { key : Str, label : Str, start : I64, end : I64, amount : I64, delta : Bool }

reconcile : List(Comparisons.Step) -> Try(List(Balance), Comparisons.Error)
reconcile = |steps| {
	var $running = 0.I64
	var $out = []
	var $closed = Bool.False
	for s in steps {
		if $closed {
			return Err(UnexpectedStep(s.key))
		}
		first = $out.is_empty()
		amount = match s.kind {
			Opening(v) | Change(v) | Closing(v) | Subtotal(v) => v
		}
		start = $running
		delta = match s.kind {
			Opening(v) if first => {
				$running = v
				Bool.False
			}
			_ if first => return Err(MissingOpening)
			Opening(_) => return Err(UnexpectedStep(s.key))
			Change(v) => {
				next = $running.to_i128() + v.to_i128()
				if next < -9223372036854775808 or next > 9223372036854775807 {
					return Err(Overflow(s.key))
				}
				$running = next.to_i64_wrap()
				Bool.True
			}
			Closing(v) | Subtotal(v) => {
				if v != $running {
					return Err(Mismatch({ key: s.key, expected: $running, actual: v }))
				}
				$closed = match s.kind {
					Closing(_) => Bool.True
					_ => Bool.False
				}
				Bool.False
			}
		}
		$out = $out.append({ key: s.key, label: s.label, start: if (delta) start else 0, end: $running, amount, delta })
	}
	if ($closed) Ok($out) else Err(MissingClosing)
}

exact : I64, U8, Format.LocaleInfo -> Str
exact = |value, decimals, locale| {
	if decimals == 0 {
		return Format.integer(value, { locale: locale })
	}
	var $s = value.to_i128().abs().to_str()
	while $s.to_utf8().len() <= decimals.to_u64() {
		$s = "0${$s}"
	}
	b = $s.to_utf8()
	n = b.len() - decimals.to_u64()
	sign = if (value < 0) "-" else ""
	"${sign}${Str.from_utf8_lossy(b.take_first(n))}${locale.decimal_separator}${Str.from_utf8_lossy(b.drop_first(n))}"
}

text : Str, F32, F32, [Left, Right, Center] -> Viz.Mark
text = |s, x, y, anchor| Viz.Mark.{
	shape: Text({
		x,
		y,
		text: s,
		anchor: match anchor {
			Left => Left
			Right => Right
			Center => Center
		},
	}),
	token: "@viz.label",
}

rule : F32, F32, F32, F32 -> Viz.Mark
rule = |x1, y1, x2, y2| PlotFrame.rule({ x1, y1, x2, y2 })

PairMode : [Dots, Stems, Slopes, Ranks, Deltas]

gap : Comparisons.Pair -> Comparisons.Value
gap = |row| match (row.left, row.right) {
	(Value(a), Value(b)) => Value(b - a)
	(Suppressed, _) | (_, Suppressed) => Suppressed
	_ => Missing("—")
}

amount_text : Comparisons.Value, Format.LocaleInfo -> Str
amount_text = |value, locale| match value {
	Value(v) => Format.number(v, { locale: locale })
	Missing(why) => if (why.is_empty()) "—" else why
	Suppressed => "Suppressed"
}

score : Comparisons.Pair, Bool -> Comparisons.Value
score = |row, highest| if highest {
	row.right
} else {
	match gap(row) {
		Value(v) => Value(v.abs())
		other => other
	}
}

paired : Comparisons.PairProps, PairMode -> Try(Viz.Plan, Comparisons.Error)
paired = |p, mode| {
	check(p.width, p.height, p.rows.map(|row| row.key))?
	var $values = if (p.baseline == IncludeZero) [0.0.F64] else []
	match p.target {
		Target(t) if !t.is_finite() => return Err(InvalidNumber("target"))
		Target(t) => {
			$values = $values.append(t)
		}
		NoTarget => {}
	}
	for row in p.rows {
		for cell in [row.left, row.right, gap(row)] {
			match cell {
				Value(v) if !v.is_finite() => return Err(InvalidNumber(row.key))
				_ => {}
			}
		}
		points = match mode {
			Deltas => [gap(row)]
			Stems | Ranks => [row.right]
			_ => [row.left, row.right]
		}
		for point in points {
			match point {
				Value(v) => {
					$values = $values.append(v)
				}
				_ => {}
			}
		}
	}
	data = if p.order == InputOrder {
		p.rows
	} else {
		highest = p.order == HighestFirst
		p.rows.sort_with(
			|a, b| match (score(a, highest), score(b, highest)) {
				(Value(x), Value(y)) => if (x > y) Before else if (x < y) After else Same
				(Value(_), _) => Before
				(_, Value(_)) => After
				_ => Same
			},
		)
	}
	(low, high) = match PlotFrame.domain($values, "values") {
		Ok(d) if d.low == d.high => (d.low.min(0), if (d.high == 0) 1.0 else d.high.max(0))
		Ok(d) => (d.low, d.high)
		_ => (0.0, 1.0)
	}
	before = p.endpoints.left
	after = p.endpoints.right
	start = (p.width * 0.32).min(190.0)
	end = p.width - (p.width * 0.21).min(110.0)
	stride = (p.height - 60) / data.len().to_f32()
	slope = mode == Slopes
	scale : PlotFrame.Scale
	scale = { low, high, start: if (slope) p.height - 25 else start, end: if (slope) 32 else end }
	zero = PlotFrame.project(scale, 0)
	var $marks = []
	if slope {
		$marks = [rule(start, 32, start, p.height - 25), rule(end, 32, end, p.height - 25), text(before, start, 14, Center), text(after, end, 14, Center)]
	} else {
		metric = match mode {
			Deltas => "Change"
			Stems | Ranks => after
			_ => "Change"
		}
		$marks = [
			text(Viz.fit_label(if (mode == Deltas) "${after} − ${before}" else if (mode == Dots) "● ${before}    ■ ${after}" else after, p.width - 94, 12), 8, 13, Left),
			text(metric, p.width - 8, 13, Right),
			rule(start, p.height - 25, end, p.height - 25),
			text(Format.number(low, { locale: p.locale }), start, p.height - 11, Left),
			text(Format.number(high, { locale: p.locale }), end, p.height - 11, Right),
		]
		if low <= 0 and high >= 0 {
			$marks = $marks.append(rule(zero, 25, zero, p.height - 25))
		}
	}
	match p.target {
		NoTarget => {}
		Target(t) => {
			pos = PlotFrame.project(scale, t)
			line = if (slope) rule(start, pos, end, pos) else rule(pos, 24, pos, p.height - 25)
			$marks = $marks.append({ ..line, dash: [5, 3], token: "@viz.crosshair" })
		}
	}
	var $rows = []
	var $i = 0.U64
	for row in data {
		y = 29 + ($i.to_f32() + 0.5) * stride
		left = amount_text(row.left, p.locale)
		right = amount_text(row.right, p.locale)
		change = amount_text(gap(row), p.locale)
		label = "${row.label}, ${before} ${left}, ${after} ${right}, change ${change}"
		key = row.key
		$rows = $rows.append(Viz.Row.{ key, label: row.label, cells: [left, right, change] })
		if !slope and stride >= 16.0 {
			result = if (mode == Ranks or mode == Stems) right else change
			$marks = $marks.append(text(Viz.fit_label(row.label, start - 16, 12), 6, y, Left)).append(text(Viz.fit_label(result, p.width - end - 14, 12), p.width - 6, y, Right))
		}
		match mode {
			Slopes | Dots => {
				match (row.left, row.right) {
					(Value(a), Value(b)) => {
						x1 = PlotFrame.project(scale, a)
						x2 = PlotFrame.project(scale, b)
						connector = if (slope) rule(start, x1, end, x2) else rule(x1, y, x2, y)
						$marks = $marks.append({ ..connector, key, label, part: "gap", token: if (slope) PlotFrame.colour($i) else "@viz.axis", stroke: 2 })
					}
					_ => {}
				}
				match row.left {
					Value(a) => {
						u = PlotFrame.project(scale, a)
						$marks = $marks.append(Viz.Mark.{ shape: Dot({ x: if (slope) start else u, y: if (slope) u else y, r: 4.5 }), token: "@viz.1", key, label, part: "left" })
						if slope {
							$marks = $marks.append(text(Viz.fit_label(row.label, start - 14, 12), start - 9, u, Right))
						}
					}
					_ => {}
				}
				match row.right {
					Value(b) => {
						v = PlotFrame.project(scale, b)
						$marks = $marks.append(Viz.Mark.{ shape: Box({ x: (if (slope) end else v) - 5.0, y: (if (slope) v else y) - 5.0, w: 10, h: 10 }), token: "@viz.2", key, label, part: "right" })
						if slope {
							$marks = $marks.append(text(Viz.fit_label(right, p.width - end - 15, 12), end + 9, v, Left))
						}
					}
					_ => {}
				}
			}
			_ => match if (mode == Deltas) gap(row) else row.right {
				Value(v) => {
					pos = PlotFrame.project(scale, v)
					if mode == Stems {
						$marks = $marks.append(rule(zero, y, pos, y)).append(Viz.Mark.{ shape: Dot({ x: pos, y, r: 4.5 }), key, label })
					} else {
						h = (stride * 0.6).min(28)
						$marks = $marks.append(Viz.Mark.{ shape: Box({ x: pos.min(zero), y: y - h / 2, w: (pos - zero).abs().max(0.5), h }), key, label, token: if (v < 0) "@viz.negative" else "@viz.1" })
					}
				}
				_ => {}
			}
		}
		$i = $i + 1
	}
	plan = Viz.Plan.{ title: p.title, description: "${before} and ${after}", width: p.width, height: p.height, revision: p.revision, rows: $rows, columns: [before, after, "Change"], marks: $marks, issues: if (!slope and stride < 16) [crowded] else [] }
	Ok(if (slope) Viz.layout(plan) else plan)
}

## Missing endpoints and negative changes keep keys after gap ordering.
expect {
	p = Comparisons.PairProps.{
		title: "Gap",
		order: LargestGapFirst,
		rows: [
			{ key: "a", label: "North", left: Suppressed, right: Value(4) },
			{ key: "b", label: "North", left: Value(6), right: Value(2) },
			{ key: "c", label: "East", left: Value(0), right: Value(3) },
		],
	}
	match Comparisons.dumbbell(p) {
		Ok(plan) => plan.rows.map(|r| r.key) == ["b", "c", "a"] and plan.rows.last().map_ok(|r| r.cells) == Ok(["Suppressed", "4", "Suppressed"])
		Err(_) => Bool.False
	}
}

## Editing an expense changes profit by the same number of tenths.
expect {
	p = Comparisons.BridgeProps.{
		title: "Forecast",
		decimals: 1,
		steps: [
			{ key: "plan", label: "Plan", kind: Opening(120) },
			{ key: "income", label: "Revenue", kind: Change(60) },
			{ key: "goods", label: "Supplies", kind: Change(-55) },
			{ key: "ops", label: "Operations", kind: Change(-10) },
			{ key: "freight", label: "Freight", kind: Change(-6) },
			{ key: "profit", label: "Profit", kind: Closing(109) },
		],
	}
	ok = Comparisons.bridge(p).map_ok(|plan| plan.rows.last().map_ok(|r| r.cells))
	bad = { ..p, steps: p.steps.take_first(5).append({ key: "profit", label: "Profit", kind: Closing(110) }) }
	ok == Ok(Ok(["10.9", "10.9"])) and Comparisons.bridge(bad) == Err(Mismatch({ key: "profit", expected: 109, actual: 110 }))
}
