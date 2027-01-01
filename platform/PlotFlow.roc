import PlotFrame as Frame
import Viz

## Integer flows keep input and output totals exact before projection.
PlotFlow := [].{
	Junction : { key : Str, label : Str, stage : U32, role : [Source, Transfer, Sink, Gain, Loss, Residual] }
	Transfer : { key : Str, from : Str, to : Str, volume : U64 }
	FlowProps := {
		frame : Frame.Frame,
		unit : Str,
		nodes : List(Junction),
		edges : List(Transfer),
	}
	FlowMapProps := {
		flow : FlowProps,
		positions : Dict(Str, { x : F64, y : F64 }),
		max_width : F32 ?? 16.0,
	}

	## Route volumes between stages. Explicit loss and gain nodes explain changes in totals.
	sankey : FlowProps -> Try(Viz.Plan, Frame.Error)
	sankey = |flow| diagram(flow, Channels)

	## Adjacent strata partition a common total. Colour follows the named stratum.
	alluvial : FlowProps -> Try(Viz.Plan, Frame.Error)
	alluvial = |flow| diagram(flow, Strata)

	## Display each directed edge on the supplied coordinate plane using linear stroke widths.
	flow_map : FlowMapProps -> Try(Viz.Plan, Frame.Error)
	flow_map = |props| {
		flow = props.flow
		graph = balance(flow, Network)?
		frame = flow.frame
		if !(props.max_width > 0 and props.max_width <= 48) {
			return Err(InvalidSize)
		}
		var $xs = []
		var $ys = []
		for node in flow.nodes {
			pos = props.positions.get(node.key) ? |_| MissingKey(node.key)
			$xs = $xs.append(pos.x)
			$ys = $ys.append(pos.y)
		}
		horizontal = Frame.domain($xs, "longitude")?
		vertical = Frame.domain($ys, "latitude")?
		dx = horizontal.high - horizontal.low
		dy = vertical.high - vertical.low
		if !dx.is_finite() or !dy.is_finite() or (dx == 0 and dy == 0) {
			return Err(InvalidGeometry("positions"))
		}
		scale = if (dx == 0) (frame.height - 70).to_f64() / dy else if (dy == 0) (frame.width - 112).to_f64() / dx else ((frame.height - 70).to_f64() / dy).min((frame.width - 112).to_f64() / dx)
		if !scale.is_finite() {
			return Err(InvalidGeometry("positions"))
		}
		var $points = Dict.empty()
		var $marks = []
		for node in flow.nodes {
			pos = props.positions.get(node.key) ? |_| MissingKey(node.key)
			x = (frame.width.to_f64() * 0.5 + (pos.x - horizontal.low - dx * 0.5) * scale).to_f32_wrap()
			y = (frame.height.to_f64() * 0.5 + (pos.y - vertical.low - dy * 0.5) * scale).to_f32_wrap()
			$points = $points.insert(node.key, Viz.Point.{ x, y })
			$marks = $marks.append(Viz.Mark.{ shape: Dot({ x, y, r: 5 }), token: "@viz.label", key: node.key, label: node.label })
				.append(Frame.text(Viz.fit_label(node.label, 105, 12), { x, y: y - 16, align: Mid }))
		}
		peak = flow.edges.fold(0.U64, |v, e| v.max(e.volume))
		for edge in flow.edges {
			a = $points.get(edge.from) ? |_| MissingKey(edge.from)
			b = $points.get(edge.to) ? |_| MissingKey(edge.to)
			vx = b.x - a.x
			vy = b.y - a.y
			length = (vx * vx + vy * vy).sqrt()
			if length < 0.01 {
				return Err(InvalidGeometry(edge.key))
			}
			ux = vx / length
			uy = vy / length
			stroke = props.max_width * (edge.volume.to_f64() / peak.to_f64()).to_f32_wrap()
			token = graph.tokens.get(edge.from) ?? "@viz.1"
			label = caption(edge, graph)
			head = Viz.Point.{ x: b.x - vx * 0.22, y: b.y - vy * 0.22 }
			size = (stroke + 6).min(length * 0.2)
			$marks = $marks.append(Viz.Mark.{ key: edge.key, label, token, shape: Line([a, b]), stroke })
				.append(
					Viz.Mark.{
						token,
						shape: Polygon([
							head,
							Viz.Point.{ x: head.x - size * (ux + uy * 0.65), y: head.y - size * (uy - ux * 0.65) },
							Viz.Point.{ x: head.x - size * (ux - uy * 0.65), y: head.y - size * (uy + ux * 0.65) },
						]),
					},
				)
		}
		Ok(finish(flow, { graph, marks: $marks }))
	}
}

Graph : {
	nodes : Dict(Str, PlotFlow.Junction),
	volume : Dict(Str, U64),
	tokens : Dict(Str, Str),
	stage_count : Dict(U32, U64),
	stage_size : Dict(U32, U64),
	last : U32,
}

Mode : [Channels, Strata, Network]

add : U64, { amount : U64, key : Str } -> Try(U64, Frame.Error)
add = |current, change| {
	if change.amount > 18446744073709551615 - current {
		return Err(InvalidCount(change.key))
	}
	Ok(current + change.amount)
}

balance : PlotFlow.FlowProps, Mode -> Try(Graph, Frame.Error)
balance = |flow, mode| {
	Frame.validate(flow.frame, flow.nodes.map(|n| n.key).concat(flow.edges.map(|e| e.key)))?
	if flow.edges.is_empty() or flow.nodes.is_empty() {
		return Err(EmptyData)
	}
	if flow.unit.is_empty() {
		return Err(MissingKey("unit"))
	}
	var $nodes = Dict.empty()
	var $last = 0.U32
	var $tokens = Dict.empty()
	var $groups = Dict.empty()
	for node in flow.nodes {
		$nodes = $nodes.insert(node.key, node)
		$last = $last.max(node.stage)
		group = if (mode == Strata) node.label else node.key
		token = $groups.get(group) ?? Frame.colour($groups.len())
		$groups = $groups.insert(group, token)
		$tokens = $tokens.insert(node.key, token)
	}
	var $inflow = Dict.empty()
	var $outflow = Dict.empty()
	for edge in flow.edges {
		a = $nodes.get(edge.from) ? |_| MissingKey(edge.from)
		b = $nodes.get(edge.to) ? |_| MissingKey(edge.to)
		if a.key == b.key or (mode != Network and (b.stage <= a.stage or b.stage - a.stage != 1)) {
			return Err(InvalidStage(edge.key))
		}
		if edge.volume == 0 {
			return Err(InvalidCount(edge.key))
		}
		next_in = add($inflow.get(edge.to) ?? 0, { amount: edge.volume, key: edge.to })?
		next_out = add($outflow.get(edge.from) ?? 0, { amount: edge.volume, key: edge.from })?
		$inflow = $inflow.insert(edge.to, next_in)
		$outflow = $outflow.insert(edge.from, next_out)
	}
	var $volume = Dict.empty()
	var $stage_size = Dict.empty()
	var $stage_count = Dict.empty()
	for node in flow.nodes {
		incoming = $inflow.get(node.key) ?? 0
		outgoing = $outflow.get(node.key) ?? 0
		balanced = match node.role {
			Source => incoming == 0 and outgoing > 0 and (mode == Network or node.stage == 0)
			Transfer => incoming > 0 and incoming == outgoing
			Sink => incoming > 0 and outgoing == 0 and (mode == Network or node.stage == $last)
			Loss | Residual => mode != Strata and incoming > 0 and outgoing == 0
			Gain => mode != Strata and incoming == 0 and outgoing > 0
		}
		if !balanced {
			return Err(Unbalanced(node.key))
		}
		amount = incoming.max(outgoing)
		$volume = $volume.insert(node.key, amount)
		total = add($stage_size.get(node.stage) ?? 0, { amount, key: node.key })?
		$stage_size = $stage_size.insert(node.stage, total)
		$stage_count = $stage_count.insert(node.stage, ($stage_count.get(node.stage) ?? 0.U64) + 1)
	}
	if mode != Network and $stage_count.len() != $last.to_u64() + 1 {
		return Err(InvalidStage("levels"))
	}
	Ok({ nodes: $nodes, volume: $volume, stage_size: $stage_size, stage_count: $stage_count, tokens: $tokens, last: $last })
}

caption : PlotFlow.Transfer, Graph -> Str
caption = |edge, g| {
	start = g.nodes.get(edge.from) ?? crash "caption: checked source"
	end = g.nodes.get(edge.to) ?? crash "caption: checked sink"
	"${start.label} → ${end.label} · ${edge.volume.to_str()}"
}

finish : PlotFlow.FlowProps, { graph : Graph, marks : List(Viz.Mark) } -> Viz.Plan
finish = |flow, p| {
	rows = flow.edges.map(
		|e| {
			a = p.graph.nodes.get(e.from) ?? crash "finish: checked source"
			b = p.graph.nodes.get(e.to) ?? crash "finish: checked sink"
			Viz.Row.{ key: e.key, label: caption(e, p.graph), cells: [a.label, Str.inspect(a.role), b.label, Str.inspect(b.role), e.volume.to_str()] }
		},
	)
	Frame.finish(flow.frame, { description: "Flow in ${flow.unit}. Table in input edge order.", rows, columns: ["Origin", "Origin role", "Destination", "Destination role", flow.unit], marks: p.marks })
}

diagram : PlotFlow.FlowProps, Mode -> Try(Viz.Plan, Frame.Error)
diagram = |flow, mode| {
	g = balance(flow, mode)?
	frame = flow.frame
	span = (frame.width - 130) / g.last.to_f32()
	gap = if (mode == Strata) 0.0.F32 else 21.0.F32
	bar = if (mode == Strata) 16.0.F32 else 10.0.F32
	if span <= bar + 4 {
		return Err(InvalidSize)
	}
	var $scale = frame.height.to_f64()
	for node in flow.nodes {
		count = g.stage_count.get(node.stage) ?? 1
		volume = g.stage_size.get(node.stage) ?? 1
		room = frame.height - (if (mode == Channels) 44 else 32) - (count - 1).to_f32() * gap
		if room <= 0 {
			return Err(InvalidSize)
		}
		$scale = $scale.min(room.to_f64() / volume.to_f64())
	}
	var $nodes = Dict.empty()
	var $tops = Dict.empty()
	var $marks = []
	var $labels = []
	budget = if (g.last == 1) (span * 0.48).min(180) else (span * 0.72).min(180)
	for node in flow.nodes {
		count = g.stage_count.get(node.stage) ?? 1
		volume = g.stage_size.get(node.stage) ?? 1
		group_height = ($scale * volume.to_f64()).to_f32_wrap() + (count - 1).to_f32() * gap
		y = $tops.get(node.stage) ?? (frame.height - group_height) * 0.5
		amount = g.volume.get(node.key) ?? crash "diagram: checked node volume"
		h = (amount.to_f64() * $scale).to_f32_wrap()
		x = 65 + node.stage.to_f32() * span - bar * 0.5
		rect = Viz.Rect.{ x, y, w: bar, h }
		$nodes = $nodes.insert(node.key, rect)
		$tops = $tops.insert(node.stage, y + h + gap)
		label = "${node.label} · ${amount.to_str()}"
		$marks = $marks.append(Viz.Mark.{ key: node.key, label, shape: Box(rect), token: g.tokens.get(node.key) ?? "@viz.1" })
		if mode == Channels or h > 16 {
			(label_x, align, max_w) = if node.stage == 0 {
				(x, Start, (frame.width - x - 6).min(budget))
			} else if node.stage == g.last {
				(x + bar, End, (x + bar - 6).min(budget))
			} else {
				center = x + bar * 0.5
				half = (center - 6).min(frame.width - center - 6)
				(center, Mid, (half * 2).min(budget))
			}
			$labels = $labels.append(Frame.text(Viz.fit_label(label, max_w.max(0), 12), { x: label_x, y: if (mode == Channels) y - 11 else y + h * 0.5, align }))
		}
	}
	var $tails = Dict.empty()
	var $heads = Dict.empty()
	for edge in flow.edges {
		a = $nodes.get(edge.from) ?? crash "diagram: checked edge"
		b = $nodes.get(edge.to) ?? crash "diagram: checked edge"
		top = $tails.get(edge.from) ?? a.y
		end = $heads.get(edge.to) ?? b.y
		width = (edge.volume.to_f64() * $scale).to_f32_wrap()
		var $upper = []
		var $lower = []
		for i in 0.U64..<17 {
			t = i.to_f32() / 16
			x = a.x + bar + (b.x - a.x - bar) * t
			y = top + (end - top) * (t * t * (3 - 2 * t))
			$upper = $upper.append(Viz.Point.{ x, y })
			$lower = $lower.append(Viz.Point.{ x, y: y + width })
		}
		fill = g.tokens.get(edge.from) ?? "@viz.1"
		$marks = $marks.append(Viz.Mark.{ key: edge.key, label: caption(edge, g), token: "${fill}*0.5", shape: Polygon($upper.concat(Frame.reversed($lower))) })
		$tails = $tails.insert(edge.from, top + width)
		$heads = $heads.insert(edge.to, end + width)
	}
	Ok(finish(flow, { graph: g, marks: $marks.concat($labels) }))
}

fixture : PlotFlow.FlowProps
fixture = PlotFlow.FlowProps.{
	frame: { title: "Dispatch" },
	unit: "Parcels",
	nodes: [{ key: "a", stage: 0, label: "Hub", role: Source }, { key: "b", stage: 1, label: "Truck", role: Transfer }, { key: "c", stage: 2, label: "Door", role: Sink }],
	edges: [{ key: "ab", from: "a", to: "b", volume: 400 }, { key: "bc", from: "b", to: "c", volume: 400 }],
}

## Unexplained loss is a keyed error.
expect PlotFlow.sankey({ ..fixture, edges: [{ key: "ab", from: "a", to: "b", volume: 400 }, { key: "bc", from: "b", to: "c", volume: 399 }] }) == Err(Unbalanced("b"))

## Explicit loss is valid for a Sankey but would change a cohort's alluvial population.
expect {
	flow = { ..fixture, nodes: fixture.nodes.append({ key: "d", stage: 2, label: "Damage", role: Loss }), edges: [{ key: "ab", from: "a", to: "b", volume: 400 }, { key: "bc", from: "b", to: "c", volume: 399 }, { key: "bd", from: "b", to: "d", volume: 1 }] }
	PlotFlow.sankey(flow).map_ok(|p| p.rows.len()) == Ok(3) and PlotFlow.alluvial(flow) == Err(Unbalanced("d"))
}

## Equal volumes produce equal ribbon widths at both endpoints.
expect {
	match PlotFlow.alluvial(fixture) {
		Ok(plan) => plan.marks.keep_if(|m| m.key == "ab" or m.key == "bc").all(
			|m| match m.shape {
				Polygon(points) => points.first().map_ok(|p| p.y) == Ok(16.0) and points.last().map_ok(|p| p.y) == Ok(324.0)
				_ => Bool.False
			},
		)
		Err(_) => Bool.False
	}
}

## Summing a second edge cannot overflow U64.
expect add(18446744073709551615, { amount: 1, key: "Limit" }) == Err(InvalidCount("Limit"))

## A flow map requires an explicit location for every node.
expect {
	p = PlotFlow.FlowMapProps.{ flow: fixture, positions: Dict.empty().insert("a", { x: 0.0, y: 1.0 }).insert("b", { x: 5.0, y: 1.0 }) }
	PlotFlow.flow_map(p) == Err(MissingKey("c")) and PlotFlow.flow_map({ ..p, positions: p.positions.insert("c", { x: 8.0, y: 6.0 }) }).map_ok(|plan| plan.rows.map(|r| r.key)) == Ok(["ab", "bc"])
}

## Sankey aligns outer stage labels inward and paints all node labels after edge ribbons.
expect {
	flow = {
		..fixture,
		nodes: [
			{ key: "a", stage: 0, label: "Retail", role: Source },
			{ key: "b", stage: 1, label: "Central", role: Transfer },
			{ key: "c", stage: 2, label: "Collection", role: Sink },
		],
		edges: [{ key: "ab", from: "a", to: "b", volume: 1420 }, { key: "bc", from: "b", to: "c", volume: 1420 }],
	}
	match PlotFlow.sankey(flow) {
		Ok(plan) => {
			var $last_ribbon = 0.U64
			var $first_text = plan.marks.len()
			var $anchors = []
			var $has_full = Bool.False
			for (m, i) in plan.marks.map_with_index(|m, i| (m, i)) {
				match m.shape {
					Polygon(_) => {
						$last_ribbon = i
					}
					Text(t) => {
						if $first_text == plan.marks.len() {
							$first_text = i
						}
						$anchors = $anchors.append(t.anchor)
						if t.text == "Collection · 1420" {
							$has_full = Bool.True
						}
					}
					_ => {}
				}
			}
			$first_text > $last_ribbon and $anchors == [Left, Center, Right] and $has_full
		}
		Err(_) => Bool.False
	}
}
