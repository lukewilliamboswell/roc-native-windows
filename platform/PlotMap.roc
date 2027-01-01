import Radix
import PlotFrame as Frame
import Viz

## Thematic views of app-supplied region outlines. Coordinates increase downwards.
PlotMap := [].{
	Region : {
		key : Str,
		label : Str,
		polygon : List({ x : F64, y : F64 }),
		value : [Value(F64), Missing(Str), Suppressed],
	}
	ChoroplethProps := {
		frame : Frame.Frame,
		regions : List(Region),
		breaks : List(F64),
		emphasis : List(Str) ?? [],
		labels : [Inside, NoLabels, CalloutRail] ?? Inside,
		normalize : [Raw, Per({ populations : Dict(Str, F64), basis : F64, unit : Str })] ?? Raw,
		symbols : [NoSymbols, Proportional({ max_radius : F32 })] ?? NoSymbols,
		insets : Dict(Str, Viz.Rect) ?? Dict.empty(),
	}

	## Breakpoints start inclusive classes. Missing and suppressed regions have no rank.
	choropleth : ChoroplethProps -> Try(Viz.Plan, Frame.Error)
	choropleth = |props| {
		frame = props.frame
		keys = props.regions.map(|region| region.key)
		Frame.validate(frame, keys)?
		key_set = Set.from_list(keys)
		emphasis = Set.from_list(props.emphasis)
		for key in props.emphasis.concat(props.insets.keys()) {
			if !key_set.contains(key) {
				return Err(MissingKey(key))
			}
		}
		if props.breaks.len() > 4 {
			return Err(InvalidCount("breaks"))
		}
		var $previous = 0.0.F64
		var $first = Bool.True
		for edge in props.breaks {
			if !edge.is_finite() or (!$first and edge <= $previous) {
				return Err(InvalidOrder("breaks"))
			}
			$previous = edge
			$first = Bool.False
		}
		basis = match props.normalize {
			Raw => "Value"
			Per(rate) => {
				if !rate.basis.is_finite() or rate.basis <= 0 or rate.unit.is_empty() {
					return Err(InvalidBase("population"))
				}
				"Per ${Frame.number(frame, rate.basis)} ${rate.unit}"
			}
		}
		var $xs = []
		var $ys = []
		var $samples = []
		var $max = 0.0.F64
		for region in props.regions {
			if region.polygon.len() < 3 {
				return Err(InvalidGeometry(region.key))
			}
			for pt in region.polygon {
				if !pt.x.is_finite() or !pt.y.is_finite() {
					return Err(NonFinite(region.key))
				}
				if !props.insets.contains(region.key) {
					$xs = $xs.append(pt.x)
					$ys = $ys.append(pt.y)
				}
			}
			sample = observe(region, props)?
			if sample.amount < 0 and props.symbols != NoSymbols {
				return Err(InvalidRange(region.key))
			}
			$max = $max.max(sample.amount)
			$samples = $samples.append(sample)
		}
		rail = if (props.labels == CalloutRail) (frame.width * 0.32).max(frame.width.min(420.0) * 0.38).min(220.0) else 0.0
		rect = Viz.Rect.{ x: 12, y: 12, w: frame.width - 24 - rail, h: frame.height - 60 }
		bounds = if $xs.is_empty() {
			{ x: { low: 0.0, high: 1.0 }, y: { low: 0.0, high: 1.0 } }
		} else {
			{ x: Frame.domain($xs, "longitude")?, y: Frame.domain($ys, "latitude")? }
		}
		var $marks = []
		var $centers = []
		for sample in $samples {
			projected = match props.insets.get(sample.region.key) {
				Ok(port) => {
					if !(port.x >= 0 and port.y >= 0 and port.w > 0 and port.h > 0 and port.x + port.w <= rect.x + rect.w and port.y + port.h <= rect.y + rect.h) {
						return Err(InvalidGeometry(sample.region.key))
					}
					region = sample.region
					points(region, { rect: port, x: Frame.domain(region.polygon.map(|p| p.x), region.key)?, y: Frame.domain(region.polygon.map(|p| p.y), region.key)? })?
				}
				Err(_) => points(sample.region, { rect, x: bounds.x, y: bounds.y })?
			}
			key = sample.region.key
			label = "${sample.region.label} · ${sample.display}"
			token = if (sample.known) "@viz.seq.${sample.class.to_str()}" else "@map.land"
			$marks = $marks.append(Viz.Mark.{ shape: Polygon(projected.outline), token, key, label })
			highlighted = emphasis.contains(key)
			$marks = $marks.append(Viz.Mark.{ shape: Line(projected.outline), token: if (highlighted) "@map.selection" else "@map.separator", stroke: if (highlighted) 3.0 else 1.0 })
			midpoint = projected.center
			$centers = $centers.append({ midpoint, label, name: sample.region.label, display: sample.display })
			match props.symbols {
				NoSymbols => {}
				Proportional({ max_radius }) => {
					if !(max_radius > 0 and max_radius <= frame.width.min(frame.height) * 0.5) {
						return Err(InvalidSize)
					}
					if sample.known and sample.amount > 0 {
						radius = max_radius * (sample.amount / $max).sqrt().to_f32_wrap()
						$marks = $marks.append(Viz.Mark.{ shape: Dot({ x: midpoint.x, y: midpoint.y, r: radius }), token: "@viz.1", key, label, part: "volume" })
					}
				}
			}
		}
		var $issues = []
		match props.labels {
			Inside => {
				for point in $centers {
					$marks = $marks.append(Frame.text(point.label, { x: point.midpoint.x, y: point.midpoint.y, align: Mid }))
				}
			}
			NoLabels => {}
			CalloutRail => {
				spacing = rect.h / $centers.len().to_f32()
				if spacing < 17 {
					$issues = $issues.append(Viz.Issue.{ code: "rail-density", message: "Increase map height to show all callouts. Values remain in the table." })
				} else {
					ordered = Radix.order($centers, |point| Radix.float(point.midpoint.y.to_f64()))
					var $y = rect.y + spacing * 0.5
					for point in ordered {
						x = rect.x + rect.w + 6.0
						$marks = $marks.append(Viz.Mark.{ shape: Line([point.midpoint, Viz.Point.{ x: x - 5, y: $y }, Viz.Point.{ x, y: $y }]), stroke: 1.0, token: "@viz.axis" })
						$marks = $marks.append(Frame.text(fit_callout(point.name, point.display, (rail - 9.0).max(0.0)), { x: x + 3, y: $y, align: Start }))
						$y = $y + spacing
					}
				}
			}
		}
		var $legend = ["< all"]
		for edge in props.breaks {
			$legend = $legend.append("≥ ${Frame.number(frame, edge)}")
		}
		step = (frame.width - 20.0) / $legend.len().to_f32()
		var $i = 0.U64
		for label in $legend {
			x = 10.0 + $i.to_f32() * step
			y = frame.height - 16.0
			caption = if $i == 0 {
				match props.breaks.first() {
					Ok(limit) => "< ${Frame.number(frame, limit)}"
					Err(_) => "All"
				}
			} else label
			$marks = $marks.append(Viz.Mark.{ shape: Box({ x, y: y - 5, w: 10, h: 10 }), token: "@viz.seq.${($i + 1).to_str()}" })
			$marks = $marks.append(Frame.text(caption, { x: x + 14, y, align: Start }))
			$i = $i + 1
		}
		$marks = $marks.append(Frame.text(basis, { x: 10, y: frame.height - 35, align: Start }))
		ranked = Radix.order($samples, |sample| if (sample.known) U64.highest - Radix.float(sample.amount) else U64.highest)
		rows = ranked.map(|s| Viz.Row.{ key: s.region.key, label: s.region.label, cells: [s.display, s.population, if (s.known) s.class.to_str() else "—"] })
		result = Frame.finish(frame, { description: "${basis} by territory, ordered by descending value", marks: $marks, columns: [basis, "Population", "Class"], rows })
		Ok({ ..result, issues: $issues })
	}
}

Sample : { region : PlotMap.Region, amount : F64, known : Bool, population : Str, display : Str, class : U64 }

fit_callout : Str, Str, F32 -> Str
fit_callout = |name, display, width| {
	full = "${name} · ${display}"
	if Viz.measure(full, 12) <= width {
		return full
	}
	suffix = " · ${display}"
	name_room = width - Viz.measure(suffix, 12)
	if name_room >= Viz.measure("…", 12) {
		short_name = Viz.fit_label(name, name_room, 12)
		if !short_name.is_empty() {
			return "${short_name}${suffix}"
		}
	}
	if Viz.measure(display, 12) <= width {
		display
	} else {
		Viz.fit_label(display, width, 12)
	}
}

observe : PlotMap.Region, PlotMap.ChoroplethProps -> Try(Sample, Frame.Error)
observe = |region, props| {
	match region.value {
		Value(v) => {
			if !v.is_finite() {
				return Err(NonFinite(region.key))
			}
			ratio = match props.normalize {
				Raw => { amount: v, population: "—" }
				Per(rate) => {
					population = rate.populations.get(region.key) ? |_| MissingKey(region.key)
					if population <= 0 or !population.is_finite() {
						return Err(InvalidBase(region.key))
					}
					{ amount: (v / population) * rate.basis, population: Frame.number(props.frame, population) }
				}
			}
			if !ratio.amount.is_finite() {
				return Err(NonFinite(region.key))
			}
			class = 1 + props.breaks.keep_if(|edge| edge <= ratio.amount).len()
			Ok({ region, known: Bool.True, amount: ratio.amount, population: ratio.population, class, display: Frame.number(props.frame, ratio.amount) })
		}
		_ => {
			display = match region.value {
				Missing(why) => "No data · ${why}"
				_ => "Suppressed"
			}
			Ok({ region, known: Bool.False, amount: 0.0, population: "—", display, class: 0 })
		}
	}
}

points : PlotMap.Region, { rect : Viz.Rect, x : Frame.Domain, y : Frame.Domain } -> Try({ outline : List(Viz.Point), center : Viz.Point }, Frame.Error)
points = |region, p| {
	dx = p.x.high - p.x.low
	dy = p.y.high - p.y.low
	if dx <= 0 or dy <= 0 or !dx.is_finite() or !dy.is_finite() {
		return Err(InvalidGeometry(region.key))
	}
	scale = (p.rect.w.to_f64() / dx).min(p.rect.h.to_f64() / dy)
	ox = p.rect.x.to_f64() + (p.rect.w.to_f64() - dx * scale) * 0.5
	oy = p.rect.y.to_f64() + (p.rect.h.to_f64() - dy * scale) * 0.5
	projected = region.polygon.map(|pt| Viz.Point.{ x: (ox + (pt.x - p.x.low) * scale).to_f32_wrap(), y: (oy + (pt.y - p.y.low) * scale).to_f32_wrap() })
	first = projected.first() ? |_| InvalidGeometry(region.key)
	outline = projected.append(first)
	var $a = first
	var $area = 0.0.F64
	var $x = 0.0.F64
	var $y = 0.0.F64
	for b in outline.drop_first(1) {
		cross = $a.x.to_f64() * b.y.to_f64() - b.x.to_f64() * $a.y.to_f64()
		$area = $area + cross
		$x = $x + ($a.x.to_f64() + b.x.to_f64()) * cross
		$y = $y + ($a.y.to_f64() + b.y.to_f64()) * cross
		$a = b
	}
	if !$area.is_finite() or $area == 0 {
		return Err(InvalidGeometry(region.key))
	}
	Ok({ outline, center: Viz.Point.{ x: ($x / (3 * $area)).to_f32_wrap(), y: ($y / (3 * $area)).to_f32_wrap() } })
}

## A rate on a class boundary enters the higher class, while missing data stays unranked.
expect {
	shape = [{ x: 0.0.F64, y: 0.0.F64 }, { x: 1.0, y: 0.0 }, { x: 0.0, y: 1.0 }]
	match PlotMap.choropleth({
		frame: { title: "Return rate" },
		breaks: [20.0],
		regions: [{ key: "south", label: "South", polygon: shape, value: Suppressed }, { key: "west", label: "West", polygon: shape, value: Value(3.0) }],
		normalize: Per({ populations: Dict.empty().insert("west", 15.0), basis: 100.0, unit: "orders" }),
		symbols: Proportional({ max_radius: 15.0 }),
		labels: CalloutRail,
	}) {
		Ok(plan) => plan.rows.map(|r| r.cells) == [["20", "15", "2"], ["Suppressed", "—", "—"]]
		Err(_) => Bool.False
	}
}

## Repeated breakpoints and zero-area polygons fail before the plan reaches Canvas.
expect {
	p = PlotMap.ChoroplethProps.{
		frame: { title: "Districts" },
		breaks: [0.0, 0.0],
		regions: [{ key: "north", label: "North", polygon: [{ x: 0, y: 0 }, { x: 1, y: 1 }, { x: 2, y: 2 }], value: Missing("survey") }],
	}
	PlotMap.choropleth(p) == Err(InvalidOrder("breaks")) and PlotMap.choropleth({ ..p, breaks: [] }) == Err(InvalidGeometry("north"))
}

## Long region names truncate only the name prefix so numeric values stay intact.
expect {
	fit_callout("Central Market", "18.27", 208.0) == "Central Market · 18.27"
		and fit_callout("Greater Metropolitan Central Market", "18.27", 140.0).ends_with("… · 18.27")
}
