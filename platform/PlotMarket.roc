import Radix
import PlotFrame as Frame
import Viz

## Area and width both carry quantitative meaning in these layouts.
PlotMarket := [].{
	Share : { key : Str, label : Str, volume : F64 }
	Segment : { key : Str, label : Str, volume : F64, parts : List(Share) }
	MixProps := { frame : Frame.Frame, segments : List(Segment) }

	## A column's width is its share of total volume. Blocks partition each column.
	marimekko : MixProps -> Try(Viz.Plan, Frame.Error)
	marimekko = |props| mix(props, Columns)

	## Join neighboring volumes in input order, then divide the longest side by their shares.
	treemap : MixProps -> Try(Viz.Plan, Frame.Error)
	treemap = |props| mix(props, Tiles)

	## A continuous strip of nested shares. Parent blocks occupy the first row.
	nested_shares : MixProps -> Try(Viz.Plan, Frame.Error)
	nested_shares = |props| mix(props, Strips)

	Cost : { key : Str, label : Str, volume : F64, unit_cost : F64 }
	CostCurveProps := {
		frame : Frame.Frame,
		items : List(Cost),
		price : [NoPrice, Price(F64)] ?? NoPrice,
		unit : Str,
	}

	## Width encodes volume and signed height encodes unit cost.
	cost_curve : CostCurveProps -> Try(Viz.Plan, Frame.Error)
	cost_curve = |props| {
		frame = props.frame
		Frame.validate(frame, props.items.map(|item| item.key))?
		if props.unit.is_empty() {
			return Err(MissingKey("unit"))
		}
		var $costs = match props.price {
			NoPrice => [0.0]
			Price(amount) => [0.0, amount]
		}
		var $total = 0.0.F64
		for item in props.items {
			if !item.volume.is_finite() or item.volume <= 0 {
				return Err(InvalidBase(item.key))
			}
			if !(item.volume * item.unit_cost).is_finite() {
				return Err(NonFinite(item.key))
			}
			$costs = $costs.append(item.unit_cost)
			$total = $total + item.volume
		}
		if !$total.is_finite() {
			return Err(NonFinite("total"))
		}
		bounds = Frame.domain($costs, "price")?
		y = { low: bounds.low, high: bounds.high, start: frame.height - 40, end: 30.0.F32 }
		x = { low: 0.0.F64, high: $total, start: 60.0.F32, end: frame.width - 14 }
		zero = Frame.project(y, 0)
		sorted = Radix.order(props.items, |item| Radix.float(item.unit_cost))
		var $marks = Frame.x_labels(frame, { scale: x, y: frame.height - 25 }).concat(Frame.y_labels(frame, y))
			.append(Frame.text("Cumulative ${props.unit}", { x: (x.start + x.end) * 0.5, y: frame.height - 9, align: Mid }))
		var $rows = []
		var $volume = 0.0.F64
		for item in sorted {
			left = Frame.project(x, $volume)
			$volume = $volume + item.volume
			right = Frame.project(x, $volume)
			top = Frame.project(y, item.unit_cost)
			token = if (item.unit_cost < 0) "@viz.negative" else "@viz.1"
			cost = Frame.number(frame, item.unit_cost)
			quantity = Frame.number(frame, item.volume)
			label = "${item.label} · ${cost} × ${quantity} ${props.unit}"
			if right > left and top != zero {
				$marks = $marks.append(Viz.Mark.{ key: item.key, label, token, shape: Box({ x: left, y: zero.min(top), w: right - left, h: (top - zero).abs() }) })
			}
			if right - left > 46 {
				$marks = $marks.append(Frame.text(Viz.fit_label(item.label, right - left - 6, 12), { x: (left + right) * 0.5, y: if (top <= zero) top - 13 else top + 13, align: Mid }))
			}
			$rows = $rows.append(Viz.Row.{ key: item.key, label: item.label, cells: [quantity, cost, Frame.number(frame, item.unit_cost * item.volume), Frame.number(frame, $volume)] })
		}
		$marks = $marks.append(Frame.rule({ x1: x.start, y1: zero, x2: x.end, y2: zero }))
		match props.price {
			Price(price) => {
				at = Frame.project(y, price)
				$marks = $marks.append(Viz.Mark.{ shape: Line([Viz.Point.{ x: x.start, y: at }, Viz.Point.{ x: x.end, y: at }]), token: "@viz.label", foreground: Bool.True, dash: [5, 3], stroke: 2 })
			}
			NoPrice => {}
		}
		Ok(Frame.finish(frame, { description: "Signed unit cost against cumulative volume. Widths are in ${props.unit}.", marks: $marks, rows: $rows, columns: [props.unit, "Unit cost", "Total cost", "Cumulative"] }))
	}
}

Allocation : { key : Str, label : Str, volume : F64, rect : Viz.Rect }

Block : { items : List(PlotMarket.Share), total : F64, rect : Viz.Rect }

## Pair adjacent volumes from the bottom up. On the way down each
## rectangle has at most two children and only needs their cached sums.
## A level has half as many nodes as the previous level, rounded up.
tiles : Block -> List(Viz.Rect)
tiles = |root| {
	var $levels = [root.items.map(|item| item.volume)]
	var $count = root.items.len()
	while $count > 1 {
		previous = $levels.last() ?? crash "first level exists"
		var $parents = []
		var $i = 0.U64
		while $i < $count {
			left = previous.get($i) ?? crash "leaf within level"
			right = previous.get($i + 1) ?? 0
			$parents = $parents.append(left + right)
			$i = $i + 2
		}
		$count = $parents.len()
		$levels = $levels.append($parents)
	}
	var $rects = [root.rect]
	var $next = $levels.len() - 1
	while $next > 0 {
		$next = $next - 1
		volumes = $levels.get($next) ?? crash "child level exists"
		var $children = []
		for rect in $rects {
			left = volumes.get($children.len()) ?? crash "every tile has a child"
			match volumes.get($children.len() + 1) {
				Err(_) => {
					$children = $children.append(rect)
				}
				Ok(right) => {
					ratio = (left / (left + right)).to_f32_wrap()
					if rect.w >= rect.h {
						dx = rect.w * ratio
						$children = $children.append({ ..rect, w: dx }).append({ ..rect, x: rect.x + dx, w: rect.w - dx })
					} else {
						dy = rect.h * ratio
						$children = $children.append({ ..rect, h: dy }).append({ ..rect, y: rect.y + dy, h: rect.h - dy })
					}
				}
			}
		}
		$rects = $children
	}
	$rects
}

## Sequential slices share exact boundaries. Only the treemap needs a hierarchy.
allocate : Block, [Columns, Tiles, Strips] -> List(Allocation)
allocate = |root, mode| {
	if mode == Tiles {
		rects = tiles(root)
		return root.items.map_with_index(|item, i| { key: item.key, label: item.label, volume: item.volume, rect: rects.get(i) ?? crash "one rectangle per input" })
	}
	rect = root.rect
	var $mass = 0.0.F64
	var $last = 0.0.F32
	var $out = []
	for item in root.items {
		$mass = $mass + item.volume
		ratio = ($mass / root.total).min(1.0).to_f32_wrap()
		if mode == Strips {
			x = rect.w * ratio
			$out = $out.append({ key: item.key, label: item.label, volume: item.volume, rect: { ..rect, x: rect.x + $last, w: x - $last } })
			$last = x
		} else {
			y = rect.h * ratio
			$out = $out.append({ key: item.key, label: item.label, volume: item.volume, rect: { ..rect, y: rect.y + $last, h: y - $last } })
			$last = y
		}
	}
	$out
}

mix : PlotMarket.MixProps, [Columns, Tiles, Strips] -> Try(Viz.Plan, Frame.Error)
mix = |props, mode| {
	frame = props.frame
	Frame.validate(frame, props.segments.map(|s| s.key))?
	var $total = 0.0.F64
	var $keys = Set.empty()
	var $palette = Dict.empty()
	for segment in props.segments {
		if !segment.volume.is_finite() or segment.volume <= 0 {
			return Err(InvalidBase(segment.key))
		}
		var $sum = 0.0.F64
		for part in segment.parts {
			if part.key.is_empty() {
				return Err(MissingKey(segment.key))
			}
			if $keys.contains(part.key) {
				return Err(DuplicateKey(part.key))
			}
			$keys = $keys.insert(part.key)
			if !(part.volume >= 0 and part.volume.is_finite()) {
				return Err(InvalidRange(part.key))
			}
			if !$palette.contains(part.label) {
				$palette = $palette.insert(part.label, Frame.colour($palette.len()))
			}
			$sum = $sum + part.volume
		}
		if ($sum - segment.volume).abs() > segment.volume * 0.000000001 {
			return Err(Unbalanced(segment.key))
		}
		$total = $total + segment.volume
	}
	if !$total.is_finite() {
		return Err(NonFinite("total"))
	}
	panel = Viz.Rect.{ x: 5, y: 5, w: frame.width - 10, h: frame.height - 10 }
	groups = props.segments.map(|s| { key: s.key, label: s.label, volume: s.volume })
	placements = allocate({ rect: panel, items: groups, total: $total }, if (mode == Tiles) Tiles else Strips)
	var $rows = []
	var $marks = []
	var $issues = []
	var $i = 0.U64
	for placed in placements {
		segment = props.segments.get($i) ?? crash "mix: partition preserves input order"
		rect = placed.rect
		band = if (mode == Strips) rect.h * 0.35 else 0.0
		if mode == Strips and rect.w > 0 {
			$marks = $marks.append(Viz.Mark.{ shape: Box({ ..rect, h: band }), token: "@viz.2*0.25" })
		}
		target = { ..rect, y: rect.y + band, h: rect.h - band }
		parts = allocate({ rect: target, items: segment.parts.keep_if(|p| p.volume > 0), total: segment.volume }, mode)
		for part in parts {
			token = $palette.get(part.label) ?? crash "mix: validated category"
			share = Frame.percent(frame, part.volume / segment.volume)
			label = "${segment.label} · ${part.label} · ${share}"
			r = part.rect
			if r.w > 0 and r.h > 0 {
				$marks = $marks.append(Viz.Mark.{ key: part.key, series: segment.key, label, shape: Box(r), token: "${token}*0.55" })
				if r.w > 60 and r.h > 42 {
					$marks = $marks.append(Frame.text(Viz.fit_label(part.label, r.w - 4, 12), { x: r.x + r.w * 0.5, y: r.y + r.h * 0.5 - 8, align: Mid })).append(Frame.text(share, { x: r.x + r.w * 0.5, y: r.y + r.h * 0.5 + 9, align: Mid }))
				}
			} else {
				$issues = $issues.append(Viz.Issue.{ key: part.key, code: "precision", message: "Area is below the available resolution. Read the value in the table." })
			}
		}
		for part in segment.parts {
			$rows = $rows.append(Viz.Row.{ key: part.key, label: part.label, cells: [segment.label, Frame.number(frame, part.volume), Frame.percent(frame, part.volume / segment.volume), Frame.percent(frame, part.volume / $total)] })
		}
		if rect.w > 42 and rect.h > 18 {
			$marks = $marks.append(Frame.text(Viz.fit_label(segment.label, rect.w - 4, 12), { x: rect.x + rect.w * 0.5, y: rect.y + if (band > 0) band * 0.5 else 10, align: Mid }))
		}
		$i = $i + 1
	}
	plan = Frame.finish(frame, { description: "Area represents volume within each segment", marks: $marks, rows: $rows, columns: ["Segment", "Volume", "Within segment", "Of total"] })
	Ok({ ..plan, issues: $issues })
}

## Allocated leaf areas equal the product of the segment and category shares.
expect {
	shares = [{ key: "a", label: "A", volume: 1.0.F64 }, { key: "b", label: "B", volume: 3.0 }, { key: "c", label: "C", volume: 4.0 }]
	root = { rect: Viz.Rect.{ x: 0, y: 0, w: 80, h: 100 }, items: shares, total: 8.0.F64 }
	[Columns, Tiles, Strips].all(|mode| allocate(root, mode).map(|p| p.rect.w * p.rect.h) == [1000, 3000, 4000])
}

## Zero volume remains visible in the semantic table. Inconsistent denominators fail.
expect {
	segment = { key: "group", label: "Region", volume: 12.0.F64, parts: [{ key: "one", label: "First", volume: 12.0.F64 }, { key: "two", label: "Second", volume: 0.0 }] }
	p = PlotMarket.MixProps.{ frame: { title: "Mix" }, segments: [segment] }
	PlotMarket.treemap(p).map_ok(|plan| plan.rows.len()) == Ok(2) and PlotMarket.marimekko({ ..p, segments: [{ ..segment, volume: 9 }] }) == Err(Unbalanced("group"))
}

## Signed costs sort numerically with explicit cumulative volume.
expect PlotMarket.cost_curve({ frame: { title: "Capacity" }, unit: "MWh", items: [{ key: "new", label: "New", volume: 1, unit_cost: 3 }, { key: "reuse", label: "Reuse", volume: 5, unit_cost: -2 }] }).map_ok(|p| p.rows.map(|r| r.cells)) == Ok([["5", "-2", "-10", "5"], ["1", "3", "3", "6"]])
