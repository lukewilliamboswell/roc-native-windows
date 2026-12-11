import DiagramLayout
import layout.Layered
import layout.Route
import layout.Geom

## Typed adapters for roc-graph-layout. Resolve keys once, let the layout
## package work on compact indices, and restore keys on every result.
DiagramGraph := [].{
	Vertex := {
		key : Str,
		label : Str,
		detail : Str ?? "",
		metrics : DiagramLayout.Metrics ?? Auto,
		owner : Str ?? "",
		role : [Step, Decision, Merge, State, Start, End] ?? Step,
		position : [Automatic, Pinned(DiagramLayout.Point), Hint(DiagramLayout.Point)] ?? Automatic,
	}.{
		is_eq : _
	}

	Port : [Automatic, On([Top, Right, Bottom, Left]), Fixed({ side : [Top, Right, Bottom, Left], offset : F64 })]
	Edge := {
		key : Str,
		source : Str,
		target : Str,
		label : Str ?? "",
		output : Port ?? Automatic,
		input : Port ?? Automatic,
		kind : [Flow, Feedback, Secondary] ?? Flow,
	}.{
		is_eq : _
	}
	Input : { nodes : List(Vertex), edges : List(Edge) }
	Connection : { edge : Edge, points : List(DiagramLayout.Point), caption : [Unlabelled, At(DiagramLayout.Point), InTable], feedback : Bool }
	Station : { vertex : Vertex, rect : DiagramLayout.Rect }
	Region : { key : Str, label : Str, rect : DiagramLayout.Rect }
	Warning : [Reroute(Str), LabelInTable(Str), IterationLimit]
	Drawing : {
		cards : List(Station),
		links : List(Connection),
		groups : List(Region),
		origin : DiagramLayout.Point,
		width : F64,
		height : F64,
		warnings : List(Warning),
	}
	Error : DiagramLayout.Error

	## A breadth-first trace includes the chosen vertex. A cycle visits
	## each key once. The edge list preserves its declared order.
	trace : Input, { key : Str, direction : [Upstream, Downstream] } -> Try(List(Str), Error)
	trace = |graph, request| {
		indexed = index_graph(graph)?
		start = indexed.ids.get(request.key) ? |_| MissingNode(request.key)
		neighbours = adjacency(indexed.graph, if (request.direction == Upstream) Backwards else Forwards)
		var $seen = Set.empty().insert(start)
		var $queue = [start]
		var $out = []
		var $cursor = 0.U64
		while $cursor < $queue.len() {
			i = $queue.get($cursor) ? |_| MissingNode(request.key)
			current = graph.nodes.get(i) ? |_| MissingNode(request.key)
			$out = $out.append(current.key)
			for next in (neighbours.get(i) ?? []) {
				if !$seen.contains(next) {
					$seen = $seen.insert(next)
					$queue = $queue.append(next)
				}
			}
			$cursor = $cursor + 1
		}
		Ok($out)
	}

	## Find mutually reachable groups with two iterative DFS passes.
	## Include singleton self-loops. Keep the original edge directions.
	loops : Input -> Try(List(List(Str)), Error)
	loops = |graph| {
		indexed = index_graph(graph)?
		forward = adjacency(indexed.graph, Forwards)
		backward = adjacency(indexed.graph, Backwards)
		var $seen = Set.empty()
		var $order = []
		var $idx = 0.U64
		while $idx < graph.nodes.len() {
			var $work = [Enter($idx)]
			while !$work.is_empty() {
				pending = $work.last() ? |_| TooLarge
				$work = $work.drop_last(1)
				match pending {
					Exit(i) => {
						$order = $order.append(i)
					}
					Enter(i) => {
						if !$seen.contains(i) {
							$seen = $seen.insert(i)
							$work = $work.append(Exit(i))
							for next in (forward.get(i) ?? []) {
								$work = $work.append(Enter(next))
							}
						}
					}
				}
			}
			$idx = $idx + 1
		}
		var $visited = Set.empty()
		var $sets = []
		while !$order.is_empty() {
			root = $order.last() ? |_| TooLarge
			$order = $order.drop_last(1)
			if !$visited.contains(root) {
				var $members = []
				var $stack = [root]
				while !$stack.is_empty() {
					i = $stack.last() ? |_| TooLarge
					$stack = $stack.drop_last(1)
					if !$visited.contains(i) {
						$visited = $visited.insert(i)
						member = graph.nodes.get(i) ? |_| TooLarge
						$members = $members.append(member.key)
						$stack = $stack.concat(backward.get(i) ?? [])
					}
				}
				if $members.len() > 1 or (forward.get(root) ?? []).contains(root) {
					$sets = $sets.append($members)
				}
			}
		}
		Ok($sets)
	}

	## Measure nodes and labels, preserve rank hints and pins, and reserve
	## right-angle routing corridors. Secondary relationships do not rank.
	directed : Input, DiagramLayout.Direction -> Try(Drawing, Error)
	directed = |graph, direction| {
		indexed = index_graph(graph)?
		input = { ..Layered.default_input, graph: indexed.graph, edge_labels: indexed.labels, attachments: indexed.attachments, non_ranking_edges: indexed.secondary }
		settings = { ..Layered.default_settings, pins: indexed.pins, direction: if (direction == LeftToRight) Right else Down, layer_gap: 58.0, node_gap: 24.0, max_sweeps: 6 }
		run = { hints: indexed.hints, stability: PreserveOrder }
		match Layered.layout(input, settings, run) {
			Err(_) => Err(Unsatisfiable(indexed.constraints))
			Ok(result) => assemble(
				indexed,
				{
					layout: result.layout,
					labels: result.label_anchors,
					backwards: result.backward_edges,
					groups: [],
					warnings: [],
				},
			)
		}
	}
}

Compact : { nodes : List(DiagramLayout.Size), edges : List({ from : U64, to : U64 }) }

Position : { node : U64, x : F64, y : F64 }

Indexed : {
	model : DiagramGraph.Input,
	ids : Dict(Str, U64),
	graph : Compact,
	labels : List(Route.EdgeLabel),
	attachments : List(Route.AttachmentRule),
	pins : List(Position),
	hints : List(Position),
	secondary : List(U64),
	constraints : List(Str),
}

valid_port : DiagramGraph.Port -> Bool
valid_port = |port| match port {
	Fixed({ offset, side: _ }) => offset.is_finite() and offset >= 0 and offset <= 1
	_ => Bool.True
}

index_graph : DiagramGraph.Input -> Try(Indexed, DiagramGraph.Error)
index_graph = |model| {
	if model.nodes.len() > 8192 or model.edges.len() > 32768 {
		return Err(TooLarge)
	}
	var $ids = Dict.empty()
	var $nodes = []
	var $pins = []
	var $hints = []
	var $keys = Set.empty()
	var $constraints = []
	for vertex in model.nodes {
		if vertex.key.is_empty() {
			return Err(EmptyKey)
		}
		if $keys.contains(vertex.key) {
			return Err(DuplicateKey(vertex.key))
		}
		$keys = $keys.insert(vertex.key)
		node = $nodes.len()
		$ids = $ids.insert(vertex.key, node)
		size = DiagramLayout.measure({ key: vertex.key, label: vertex.label, detail: vertex.detail, metrics: vertex.metrics })?
		$nodes = $nodes.append(size)
		match vertex.position {
			Automatic => {}
			Pinned(point) | Hint(point) => {
				if !point.x.is_finite() or !point.y.is_finite() or point.x.abs() > 10000000 or point.y.abs() > 10000000 {
					return Err(OutOfRange(vertex.key))
				}
				position = { node, x: point.x, y: point.y }
				match vertex.position {
					Pinned(_) => {
						$pins = $pins.append(position)
						$constraints = $constraints.append(vertex.key)
					}
					_ => {
						$hints = $hints.append(position)
					}
				}
			}
		}
	}
	var $edges = []
	var $labels = []
	var $attachments = []
	var $secondary = []
	for link in model.edges {
		if link.key.is_empty() {
			return Err(EmptyKey)
		}
		if $keys.contains(link.key) {
			return Err(DuplicateKey(link.key))
		}
		$keys = $keys.insert(link.key)
		from = $ids.get(link.source) ? |_| MissingNode(link.source)
		to = $ids.get(link.target) ? |_| MissingNode(link.target)
		edge = $edges.len()
		if !link.label.is_empty() {
			width = link.label.to_utf8().len().to_f64() * 7.5 + 10.0
			if width > 8192 {
				return Err(BadMetrics(link.key))
			}
			$labels = $labels.append({ edge, width, height: 18.0, placement: Center })
		}
		if !valid_port(link.input) or !valid_port(link.output) {
			return Err(InvalidPort(link.key))
		}
		if link.output != Automatic {
			$attachments = $attachments.append({ edge, endpoint: From, attachment: link.output })
			$constraints = $constraints.append(link.key)
		}
		if link.input != Automatic {
			$attachments = $attachments.append({ edge, endpoint: To, attachment: link.input })
			$constraints = $constraints.append(link.key)
		}
		if link.kind != Flow {
			$secondary = $secondary.append(edge)
		}
		$edges = $edges.append({ from, to })
	}
	Ok({ model, graph: { nodes: $nodes, edges: $edges }, ids: $ids, pins: $pins, hints: $hints, attachments: $attachments, labels: $labels, secondary: $secondary, constraints: $constraints })
}

adjacency : Compact, [Forwards, Backwards] -> Dict(U64, List(U64))
adjacency = |graph, direction| {
	var $out = Dict.empty()
	for edge in graph.edges {
		key = if direction == Forwards {
			edge.from
		} else {
			edge.to
		}
		neighbour = if direction == Forwards {
			edge.to
		} else {
			edge.from
		}
		$out = $out.insert(key, ($out.get(key) ?? []).append(neighbour))
	}
	$out
}

Raw : {
	layout : { positions : List(DiagramLayout.Point), routes : List(Geom.Route), bounds : { x : F64, y : F64, width : F64, height : F64 } },
	backwards : List(U64),
	labels : List(DiagramLayout.Point),
	groups : List(DiagramGraph.Region),
	warnings : List(DiagramGraph.Warning),
}

## Convert world coordinates to local plan coordinates. Keep the origin to
## translate pinned positions back after relayout.
assemble : Indexed, Raw -> Try(DiagramGraph.Drawing, DiagramGraph.Error)
assemble = |indexed, raw| {
	bounds = raw.layout.bounds
	origin = { x: bounds.x - 12.0, y: bounds.y - 12.0 }
	local = |point| { x: point.x - origin.x, y: point.y - origin.y }
	var $cards = []
	var $rects = []
	for vertex in indexed.model.nodes {
		i = $cards.len()
		size = indexed.graph.nodes.get(i) ? |_| MissingNode(vertex.key)
		center = local(raw.layout.positions.get(i) ? |_| MissingNode(vertex.key))
		rect = { x: center.x - size.width * 0.5, y: center.y - size.height * 0.5, w: size.width, h: size.height }
		if $rects.any(|other| overlap({ a: rect, b: other })) {
			return Err(Collision(vertex.key))
		}
		$cards = $cards.append({ vertex, rect })
		$rects = $rects.append(rect)
	}
	var $warnings = raw.warnings
	var $links = []
	var $captions = $rects
	var $label_index = 0.U64
	for edge in indexed.model.edges {
		idx = $links.len()
		route = raw.layout.routes.get(idx) ? |_| InvalidPort(edge.key)
		# All layout calls request rectilinear routes.
		pts = match route {
			Line(a, b) => [local(a), local(b)]
			Polyline(points) => points.map(local)
			Curves(_) => return Err(InvalidPort(edge.key))
		}
		var $blocked = Bool.False
		var $step = 1.U64
		while $step < pts.len() {
			a = pts.get($step - 1) ? |_| InvalidPort(edge.key)
			b = pts.get($step) ? |_| InvalidPort(edge.key)
			segment = { x: a.x.min(b.x), y: a.y.min(b.y), w: (b.x - a.x).abs(), h: (b.y - a.y).abs() }
			if $cards.any(|other| other.vertex.key != edge.source and other.vertex.key != edge.target and overlap({ a: segment, b: other.rect })) {
				$blocked = Bool.True
			}
			$step = $step + 1
		}
		if $blocked {
			$warnings = $warnings.append(Reroute(edge.key))
		}
		caption = if edge.label.is_empty() {
			Unlabelled
		} else {
			anchor = local(raw.labels.get($label_index) ? |_| InvalidPort(edge.key))
			label = indexed.labels.get($label_index) ? |_| InvalidPort(edge.key)
			$label_index = $label_index + 1
			box = { x: anchor.x - label.width * 0.5, y: anchor.y - label.height * 0.5, w: label.width, h: label.height }
			if $blocked or $captions.any(|other| overlap({ a: box, b: other })) {
				$warnings = $warnings.append(LabelInTable(edge.key))
				InTable
			} else {
				$captions = $captions.append(box)
				At(anchor)
			}
		}
		$links = $links.append({ edge, points: if ($blocked) [] else pts, caption, feedback: edge.kind == Feedback or raw.backwards.contains(idx) })
	}
	groups = raw.groups.map(
		|group| {
			rect = group.rect
			{ ..group, rect: { ..rect, x: rect.x - origin.x, y: rect.y - origin.y } }
		},
	)
	Ok({ cards: $cards, links: $links, groups, origin, width: bounds.width + 24.0, height: bounds.height + 24.0, warnings: $warnings })
}

overlap : { a : DiagramLayout.Rect, b : DiagramLayout.Rect } -> Bool
overlap = |{ a, b }| a.x < b.x + b.w and b.x < a.x + a.w and a.y < b.y + b.h and b.y < a.y + a.h

chain : DiagramGraph.Input
chain = {
	nodes: [{ key: "a", label: "A" }, { key: "b", label: "B" }, { key: "c", label: "C" }],
	edges: [
		{ key: "call", source: "a", target: "b", label: "reserve", output: On(Right) },
		{ key: "send", source: "b", target: "c" },
		{ key: "retry", source: "c", target: "b", kind: Feedback },
	],
}

## An explicit return link leaves both dependency layers intact.
expect {
	match DiagramGraph.directed(chain, LeftToRight) {
		Err(_) => Bool.False
		Ok(layout) => layout.cards.len() == 3 and layout.links.len() == 3 and layout.links.any(|link| link.feedback)
			and layout.links.all(|link| link.points.len() >= 2)
	}
}

## A trace stops when a retry link brings it back to a visited task.
expect {
	DiagramGraph.trace(chain, { key: "c", direction: Upstream }) == Ok(["c", "b", "a"])
		and DiagramGraph.loops(chain) == Ok([["b", "c"]])
}

## Invalid pin and port coordinates never enter the router.
expect {
	DiagramGraph.directed({ nodes: [{ key: "bad", label: "Pin", position: Pinned({ x: F64.nan, y: 20 }) }], edges: [] }, TopDown) == Err(OutOfRange("bad"))
		and DiagramGraph.directed({ ..chain, edges: [{ key: "port", source: "a", target: "b", output: Fixed({ side: Bottom, offset: -0.1 }) }] }, TopDown) == Err(InvalidPort("port"))
}
