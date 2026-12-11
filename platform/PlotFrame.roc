import Viz
import Format

## Shared numeric projection and plan building for quantitative plots.
PlotFrame := [].{
	Error : [
		EmptyData,
		NonFinite(Str),
		DuplicateKey(Str),
		InvalidSize,
		InvalidRange(Str),
		InvalidBase(Str),
		InvalidOrder(Str),
		InvalidCount(Str),
		MissingKey(Str),
		InvalidGeometry(Str),
		Unbalanced(Str),
		InvalidStage(Str),
		InvalidRating(Str),
		InvalidMeasure(Str),
		IncompatibleCalendar(Str),
		IncompatibleUnit(Str),
		NoIntersection,
	]

	Domain : { low : F64, high : F64 }
	Scale : { low : F64, high : F64, start : F32, end : F32 }
	Frame := {
		title : Str,
		width : F32 ?? 680.0,
		height : F32 ?? 340.0,
		locale : Format.LocaleInfo ?? Format.en_us,
		revision : U64 ?? 0,
	}

	## The smallest frame keeps room for a measure label and two axis endpoints.
	validate : Frame, List(Str) -> Try({}, Error)
	validate = |frame, keys| {
		if !frame.width.is_finite() or !frame.height.is_finite() or frame.width < 240 or frame.height < 160 or frame.width > 100000 or frame.height > 100000 {
			return Err(InvalidSize)
		}
		PlotFrame.unique(keys)
	}

	unique : List(Str) -> Try({}, Error)
	unique = |keys| {
		if keys.is_empty() {
			return Err(EmptyData)
		}
		var $seen = Set.empty()
		for key in keys {
			if key.is_empty() {
				return Err(MissingKey("key"))
			}
			if $seen.contains(key) {
				return Err(DuplicateKey(key))
			}
			$seen = $seen.insert(key)
		}
		Ok({})
	}

	domain : List(F64), Str -> Try(Domain, Error)
	domain = |values, key| {
		first = values.first() ? |_| EmptyData
		var $lo = first
		var $hi = first
		for value in values {
			if !value.is_finite() {
				return Err(NonFinite(key))
			}
			$lo = $lo.min(value)
			$hi = $hi.max(value)
		}
		Ok({ low: $lo, high: $hi })
	}

	## Interpolate around a local origin, halving opposite extremes before subtraction.
	project : Scale, F64 -> F32
	project = |scale, value| {
		span = scale.high - scale.low
		t = if span == 0.0 {
			0.5
		} else if span.is_finite() {
			(value - scale.low) / span
		} else {
			(value * 0.5 - scale.low * 0.5) / (scale.high * 0.5 - scale.low * 0.5)
		}
		scale.start + t.max(0.0).min(1.0).to_f32_wrap() * (scale.end - scale.start)
	}

	number : Frame, F64 -> Str
	number = |frame, value| Format.number(value, { locale: frame.locale })

	percent : Frame, F64 -> Str
	percent = |frame, value| Format.percent(value, { locale: frame.locale })

	colour : U64 -> Str
	colour = |i| "@viz.${(i % 8 + 1).to_str()}"

	text : Str, { x : F32, y : F32, align : [Start, Mid, End] } -> Viz.Mark
	text = |label, pos| Viz.Mark.{
		shape: Text({
			x: pos.x,
			y: pos.y,
			text: label,
			anchor: match pos.align {
				Start => Left
				Mid => Center
				End => Right
			},
			size: 12.0,
		}),
		token: "@viz.label",
	}

	rule : { x1 : F32, y1 : F32, x2 : F32, y2 : F32 } -> Viz.Mark
	rule = |p| Viz.Mark.{ shape: Line([Viz.Point.{ x: p.x1, y: p.y1 }, Viz.Point.{ x: p.x2, y: p.y2 }]), token: "@viz.axis", stroke: 1.0 }

	x_labels : Frame, { scale : Scale, y : F32 } -> List(Viz.Mark)
	x_labels = |frame, p| if p.scale.high == p.scale.low {
		[PlotFrame.text(PlotFrame.number(frame, p.scale.low), { x: (p.scale.start + p.scale.end) / 2, y: p.y, align: Mid })]
	} else {
		[PlotFrame.text(PlotFrame.number(frame, p.scale.low), { x: p.scale.start, y: p.y, align: Start }), PlotFrame.text(PlotFrame.number(frame, p.scale.high), { x: p.scale.end, y: p.y, align: End })]
	}

	y_labels : Frame, Scale -> List(Viz.Mark)
	y_labels = |frame, scale| if scale.high == scale.low {
		[PlotFrame.text(PlotFrame.number(frame, scale.low), { x: 4, y: (scale.start + scale.end) / 2, align: Start })]
	} else {
		[PlotFrame.text(PlotFrame.number(frame, scale.low), { x: 4, y: scale.start, align: Start }), PlotFrame.text(PlotFrame.number(frame, scale.high), { x: 4, y: scale.end, align: Start })]
	}

	reversed : List(a) -> List(a)
	reversed = |items| {
		var $result = List.with_capacity(items.len())
		var $i = items.len()
		while $i > 0 {
			$i = $i - 1
			$result = $result.append(items.get($i) ?? crash "reversed: index is within input")
		}
		$result
	}
	finish : Frame, { description : Str, marks : List(Viz.Mark), columns : List(Str), rows : List(Viz.Row) } -> Viz.Plan
	finish = |frame, plan| Viz.Plan.{
		title: frame.title,
		width: frame.width,
		height: frame.height,
		revision: frame.revision,
		description: plan.description,
		marks: plan.marks,
		columns: plan.columns,
		rows: plan.rows,
	}
}

## Projection handles constant domains, mixed extremes and small differences on a large origin.
expect {
	axis = { low: 1.0e15, high: 1.0e15 + 1.0, start: 10.0, end: 110.0 }
	PlotFrame.project(axis, 1.0e15 + 0.5) == 60.0 and PlotFrame.project({ ..axis, low: -1.0e308, high: 1.0e308 }, 0.0) == 60.0 and PlotFrame.project({ ..axis, high: axis.low }, axis.low) == 60.0
}
