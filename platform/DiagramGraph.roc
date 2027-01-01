import DiagramBounds as Bounds
import DiagramLayout
import layout.Layered
import layout.ForceLayout
import layout.Route
import layout.Geom

## Typed adapters for roc-graph-layout. Resolve keys once, let the layout
## package work on compact indices, and restore keys on every result.
DiagramGraph := [].{

	## A card identified by `key`. `Pinned` fixes its position and `Hint` suggests an initial position for network layout.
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
		encoder_for : _
		parser_for : _
	}

	## Choose the side where a link meets a card. `Fixed` places it at a fraction from 0 to 1 along that side.
	Port : [Automatic, On([Top, Right, Bottom, Left]), Fixed({ side : [Top, Right, Bottom, Left], offset : F64 })]

	## Connect two vertex keys. Use `Feedback` for a return path or `Secondary` for an additional relationship.
	Edge := {
		key : Str,
		source : Str,
		target : Str,
		label : Str ?? "",
		output_label : Str ?? "",
		input_label : Str ?? "",
		output : Port ?? Automatic,
		input : Port ?? Automatic,
		kind : [Flow, Feedback, Secondary] ?? Flow,
	}.{
		is_eq : _
		encoder_for : _
		parser_for : _
	}

	## Use unique keys for nodes and links. Each edge must name two existing endpoints.
	Input : { nodes : List(Vertex), edges : List(Edge) }

	## A routed edge with its labels. `InTable` leaves the caption in the data row when it cannot fit on the route.
	Connection : { edge : Edge, port_labels : List({ text : Str, at : DiagramLayout.Point }), points : List(DiagramLayout.Point), caption : [Unlabelled, At(DiagramLayout.Point), InTable], feedback : Bool }

	## The rectangle assigned to a vertex after placement, in diagram coordinates.
	Station : { vertex : Vertex, rect : DiagramLayout.Rect }

	## Bounds of a group of cards, with its key and display label.
	Region : { key : Str, label : Str, rect : DiagramLayout.Rect }

	## A drawing can still be displayed if a route needs attention, a label moved to the table or placement reached its iteration limit.
	Warning : [Reroute(Str), LabelInTable(Str), IterationLimit]

	## Reuse these placements and routes to change highlights or build a minimap without running layout again.
	Drawing : {
		cards : List(Station),
		links : List(Connection),
		groups : List(Region),
		origin : DiagramLayout.Point,
		width : F64,
		height : F64,
		warnings : List(Warning),
	}

	## Invalid graph input or a constraint that prevents placement. `Unsatisfiable` lists the affected keys.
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

	## Report one actual closed dependency path, in edge order. The members
	## returned by loops can include several distinct cycles. A depth-first walk
	## keeps only the active ancestors when constructing the path.
	cycle : Input -> Try([Acyclic, Cycle(List(Str))], Error)
	cycle = |graph| {
		indexed = index_graph(graph)?
		forward = adjacency(indexed.graph, Forwards)
		var $done = Set.empty()
		var $active = Dict.empty()
		var $path = []
		for root in (0.U64).until(graph.nodes.len()) {
			if !$done.contains(root) {
				var $work = [Enter(root)]
				while !$work.is_empty() {
					item = $work.last() ? |_| TooLarge
					$work = $work.drop_last(1)
					match item {
						Exit(i) => {
							$done = $done.insert(i)
							$active = $active.remove(i)
							$path = $path.drop_last(1)
						}
						Enter(i) => {
							if !$done.contains(i) {
								node = graph.nodes.get(i) ? |_| TooLarge
								match $active.get(i) {
									Ok(start) => return Ok(Cycle($path.drop_first(start).append(node.key)))
									Err(_) => {}
								}
								$active = $active.insert(i, $path.len())
								$path = $path.append(node.key)
								$work = (forward.get(i) ?? []).fold_rev($work.append(Exit(i)), |next, stack| stack.append(Enter(next)))
							}
						}
					}
				}
			}
		}
		Ok(Acyclic)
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

	## Keep all supplied card centres fixed and route the relationships.
	## The drawing origin maps local plan coordinates back to world DIPs.
	manual : Input -> Try(Drawing, Error)
	manual = |graph| {
		indexed = index_graph(graph)?
		var $points = []
		for node in graph.nodes {
			match node.position {
				Pinned(point) => {
					$points = $points.append(point)
				}
				_ => return Err(Unsatisfiable([node.key]))
			}
		}
		routed = route(indexed, $points)?
		assemble(indexed, { layout: routed.layout, labels: routed.label_anchors, backwards: [], groups: [], warnings: [] })
	}

	## A secondary reporting line between two existing people. Keep its key distinct from employee and primary link keys.
	ReportingLink : { key : Str, employee : Str, manager : Str, label : Str }

	## Place one card per employee by their primary reporting line. Then route
	## additional relationships without changing the headcount or hierarchy.
	reporting : DiagramLayout.TreeProps, List(ReportingLink) -> Try(Drawing, Error)
	reporting = |props, additional| {
		tree = DiagramLayout.tree(props)?
		members = props.nodes.fold(Set.empty(), |keys, node| keys.insert(node.key))
		var $keys = members
		for person in props.nodes {
			if person.parent != Root {
				key = "reports-to/${person.key}"
				if $keys.contains(key) {
					return Err(DuplicateKey(key))
				}
				$keys = $keys.insert(key)
			}
		}
		var $cards = []
		var $edges = []
		var $visible = Set.empty()
		for branch in tree.branches {
			node = branch.node
			$visible = $visible.insert(node.key)
			rect = branch.rect
			owner = match node.parent {
				Root => ""
				Parent(manager) => manager
			}
			label = if (branch.disclosure == Closed) "+ ${node.label}" else node.label
			$cards = $cards.append(Vertex.{ key: node.key, label, detail: node.detail, owner, metrics: Measured({ width: rect.w - 52, height: rect.h - 20 }), position: Pinned({ x: rect.x + rect.w * 0.5, y: rect.y + rect.h * 0.5 }) })
			if !owner.is_empty() {
				key = "reports-to/${node.key}"
				$edges = $edges.append(Edge.{ key, source: node.key, target: owner })
			}
		}
		for link in additional {
			if link.key.is_empty() {
				return Err(EmptyKey)
			}
			if $keys.contains(link.key) {
				return Err(DuplicateKey(link.key))
			}
			$keys = $keys.insert(link.key)
			if !members.contains(link.employee) {
				return Err(MissingNode(link.employee))
			}
			if !members.contains(link.manager) {
				return Err(MissingNode(link.manager))
			}
			if link.employee == link.manager {
				return Err(Cycle([link.employee, link.employee]))
			}
			if $visible.contains(link.employee) and $visible.contains(link.manager) {
				$edges = $edges.append({ key: link.key, source: link.employee, target: link.manager, label: link.label, kind: Secondary })
			}
		}
		manual({ nodes: $cards, edges: $edges })
	}

	## Elapsed milliseconds for one step. Omit the observation when the wait is unknown.
	Wait : { key : Str, ms : U64 }

	## A step with its observed wait. `longest` marks every tie for the largest positive wait.
	OwnerStep : { vertex : Vertex, wait : [Missing, Observed(U64)], longest : Bool }

	## Steps for one owner in source order, ready for a table beside the diagram.
	OwnerGroup : { owner : Str, steps : List(OwnerStep) }

	## Build the step list even when the lane constraints cannot be satisfied.
	## First occurrence determines team and within-team order. Missing waits
	## remain distinct from zero. Mark all ties for the longest positive wait.
	owner_steps : Input, List(Wait) -> Try(List(OwnerGroup), Error)
	owner_steps = |graph, waits| {
		indexed = index_graph(graph)?
		var $observed = Dict.empty()
		var $largest = 0.U64
		for observation in waits {
			if indexed.ids.get(observation.key).is_err() {
				return Err(MissingNode(observation.key))
			}
			if $observed.get(observation.key).is_ok() {
				return Err(DuplicateKey(observation.key))
			}
			$observed = $observed.insert(observation.key, observation.ms)
			$largest = $largest.max(observation.ms)
		}
		var $owners = []
		var $groups = Dict.empty()
		for vertex in graph.nodes {
			if vertex.owner.is_empty() {
				return Err(MissingOwner(vertex.key))
			}
			if $groups.get(vertex.owner).is_err() {
				$owners = $owners.append(vertex.owner)
			}
			sample = $observed.get(vertex.key)
			wait = sample.map_ok(|ms| Observed(ms)) ?? Missing
			longest = $largest > 0 and sample == Ok($largest)
			entry = { vertex, wait, longest }
			prior = $groups.get(vertex.owner) ?? []
			$groups = $groups.remove(vertex.owner)
			$groups = $groups.insert(vertex.owner, prior.append(entry))
		}
		groups = $groups
		Ok($owners.map(|owner| { owner, steps: groups.get(owner) ?? [] }))
	}

	## The first occurrence of each owner determines lane order. Place
	## hand-offs left to right. Declare a retry or other backward edge as
	## Feedback, or point it to an earlier step in source order.
	swimlanes : Input -> Try(Drawing, Error)
	swimlanes = |graph| {
		if graph.nodes.len() > 256 {
			return Err(TooLarge)
		}
		indexed = index_graph(graph)?
		var $height = 0.F64
		var $label_width = 0.F64
		for size in indexed.graph.nodes {
			$height = $height.max(size.height)
		}
		band = $height + 64.0
		var $owners = []
		var $lane_ids = Dict.empty()
		var $prior = Dict.empty()
		var $incoming = Dict.empty()
		var $levels = []
		var $i = 0.U64
		for node in graph.nodes {
			owner = node.owner
			if owner.is_empty() {
				return Err(MissingOwner(node.key))
			}
			if $lane_ids.get(owner).is_err() {
				$lane_ids = $lane_ids.insert(owner, $owners.len())
				$owners = $owners.append(owner)
				$label_width = $label_width.max(owner.to_utf8().len().to_f64() * 9.0 + 20.0)
			}
			lane = $lane_ids.get(owner) ? |_| MissingOwner(node.key)
			y = lane.to_f64() * band + band * 0.5 + 8.0
			$levels = $levels.append(y)
			match $prior.get(owner) {
				Ok(first) => {
					$incoming = $incoming.insert($i, [first])
				}
				Err(_) => {}
			}
			$prior = $prior.insert(owner, $i)
			$i = $i + 1
		}
		var $back = []
		var $e = 0.U64
		for link in indexed.graph.edges {
			kind = graph.edges.get($e).map_ok(|edge| edge.kind) ?? Flow
			if (kind == Secondary) {
				# Dotted relationships do not constrain work order.
			} else if link.from >= link.to or kind == Feedback {
				$back = $back.append($e)
			} else {
				before = $incoming.get(link.to) ?? []
				$incoming = $incoming.remove(link.to)
				$incoming = $incoming.insert(link.to, before.append(link.from))
			}
			$e = $e + 1
		}
		positions = lane_positions(indexed, $levels, $incoming)?
		routes = route(indexed, positions)?
		bounds = routes.layout.bounds
		top = bounds.y.min(0.0)
		bottom = (bounds.y + bounds.height).max(band * $owners.len().to_f64())
		width = (bounds.width + 24.0).max($label_width)
		groups = $owners.map_with_index(
			|owner, lane| {
				key: owner,
				label: owner,
				rect: { x: bounds.x - 12.0, y: lane.to_f64() * band, w: width, h: band - 3.0 },
			},
		)
		layout = { ..routes.layout, bounds: { x: bounds.x - 12.0, y: top, width, height: bottom - top } }
		assemble(indexed, { layout, labels: routes.label_anchors, backwards: $back, groups, warnings: [] })
	}

	## Repeat a layout with the same seed and inputs. The iteration limit defaults to 64 and cannot exceed 512.
	NetworkProps := { seed : U32 ?? 0, iterations : U64 ?? 64 }

	## Seeded placement with a bounded iteration budget. For large models,
	## first collapse groups and run this calculation in a cancellable job.
	network : Input, NetworkProps -> Try(Drawing, Error)
	network = |graph, props| {
		if graph.nodes.len() > 2048 or graph.edges.len() > 8192 or props.iterations > 512 {
			return Err(TooLarge)
		}
		indexed = index_graph(graph)?
		settings = { ..ForceLayout.force_defaults, pins: indexed.pins, max_iterations: props.iterations, node_gap: 44.0 }
		run = { seed: props.seed, hints: complete_hints(indexed) }
		result = match ForceLayout.layout_force(indexed.graph, settings, run) {
			Err(_) => return Err(Unsatisfiable(indexed.constraints))
			Ok(value) => value
		}
		routes = route(indexed, result.layout.positions)?
		warnings = if result.convergence.converged {
			[]
		} else {
			[IterationLimit]
		}
		assemble(indexed, { layout: routes.layout, labels: routes.label_anchors, backwards: [], groups: [], warnings })
	}

	## Contract selected owner groups. External edges retain identity and
	## direction. Member-to-member traffic stays in the expanded graph.
	collapse : Input, List(Str) -> Try(Input, Error)
	collapse = |graph, owners| {
		indexed = index_graph(graph)?
		if owners.contains("") {
			return Err(EmptyKey)
		}
		var $by_key = Dict.empty()
		var $nodes = []
		var $emitted = Set.empty()
		for node in graph.nodes {
			if owners.contains(node.owner) {
				if indexed.ids.get(node.owner).is_ok() {
					return Err(DuplicateKey(node.owner))
				}
				$by_key = $by_key.insert(node.key, node.owner)
				if !$emitted.contains(node.owner) {
					$emitted = $emitted.insert(node.owner)
					total = graph.nodes.count_if(|v| v.owner == node.owner)
					$nodes = $nodes.append(Vertex.{ key: node.owner, label: node.owner, detail: "${total.to_str()} members" })
				}
			} else {
				$nodes = $nodes.append(node)
			}
		}
		var $edges = []
		for link in graph.edges {
			if $emitted.contains(link.key) {
				return Err(DuplicateKey(link.key))
			}
			source = $by_key.get(link.source) ?? link.source
			target = $by_key.get(link.target) ?? link.target
			if source != target or !$emitted.contains(source) {
				$edges = $edges.append({ ..link, source, target })
			}
		}
		Ok({ nodes: $nodes, edges: $edges })
	}

	## Group cards by owner key. Set `parent` to nest a team or subsystem inside another group.
	Container := { key : Str, label : Str, parent : DiagramLayout.Parent ?? Root }

	## Coordinate a layered drawing across nested group boundaries. Owner
	## names refer to container keys. Grouped placement allocates automatic
	## ports. Pins anchor the nested layout as one unit.
	architecture : Input, { groups : List(Container), direction : DiagramLayout.Direction } -> Try(Drawing, Error)
	architecture = |graph, props| {
		indexed = index_graph(graph)?
		if !indexed.attachments.is_empty() {
			return Err(Unsatisfiable(indexed.constraints))
		}
		edge_keys = graph.edges.fold(Set.empty(), |keys, edge| keys.insert(edge.key))
		var $groups = Dict.empty()
		var $children = Dict.empty()
		for group in props.groups {
			if group.key.is_empty() {
				return Err(EmptyKey)
			}
			if $groups.get(group.key).is_ok() or indexed.ids.get(group.key).is_ok() or edge_keys.contains(group.key) {
				return Err(DuplicateKey(group.key))
			}
			$groups = $groups.insert(group.key, group)
			owner = match group.parent {
				Root => ""
				Parent(key) if key.is_empty() => return Err(MissingOwner(group.key))
				Parent(key) => key
			}
			prior = $children.get(owner) ?? []
			$children = $children.remove(owner)
			$children = $children.insert(owner, prior.append(group.key))
		}
		for group in props.groups {
			match group.parent {
				Parent(key) if $groups.get(key).is_err() => return Err(MissingOwner(group.key))
				_ => {}
			}
		}
		var $owners = Dict.empty()
		for vertex in graph.nodes {
			owner = vertex.owner
			if !owner.is_empty() and $groups.get(owner).is_err() {
				return Err(MissingOwner(vertex.key))
			}
			index = indexed.ids.get(vertex.key) ? |_| MissingNode(vertex.key)
			prior = $owners.get(owner) ?? []
			$owners = $owners.remove(owner)
			$owners = $owners.insert(owner, prior.append(index))
		}
		var $stack = [""]
		var $order = []
		while !$stack.is_empty() {
			key = $stack.last() ? |_| TooLarge
			$stack = $stack.drop_last(1)
			$order = $order.append(key)
			$stack = ($children.get(key) ?? []).fold_rev($stack, |child, acc| acc.append(child))
		}
		if $order.len() != props.groups.len() + 1 {
			reachable = $order.fold(Set.empty(), |keys, key| keys.insert(key))
			outside = props.groups.find_first(|group| !reachable.contains(group.key)) ? |_| TooLarge
			var $path = []
			var $current = outside.key
			var $seen = Dict.empty()
			while !$current.is_empty() {
				match $seen.get($current) {
					Ok(i) => return Err(Cycle($path.drop_first(i).append($current)))
					Err(_) => {}
				}
				$seen = $seen.insert($current, $path.len())
				$path = $path.append($current)
				group = $groups.get($current) ? |_| MissingOwner($current)
				$current = match group.parent {
					Root => ""
					Parent(parent) => parent
				}
			}
			return Err(MissingOwner(outside.key))
		}
		var $built = Dict.empty()
		var $i = $order.len()
		while $i > 0 {
			$i = $i - 1
			key = $order.get($i) ? |_| TooLarge
			var $members = ($owners.get(key) ?? []).map(|index| Node(index))
			for child in ($children.get(key) ?? []) {
				nested = $built.get(child) ? |_| MissingOwner(child)
				$members = $members.append(Nested(nested))
				$built = $built.remove(child)
			}
			if $members.is_empty() {
				return Err(MissingOwner(key))
			}
			caption = $groups.get(key).map_ok(|g| g.label) ?? ""
			block = Layered.group({
				..Layered.default_group_options,
				children: $members,
				padding: { top: 32.0, right: 14.0, bottom: 14.0, left: 14.0 },
				min_width: caption.to_utf8().len().to_f64() * 9.0 + 24.0,
			})
			$built = $built.insert(key, block)
		}
		root = $built.get("") ? |_| TooLarge
		input = {
			..Layered.default_grouped_input,
			root,
			nodes: indexed.graph.nodes,
			edges: indexed.graph.edges.map(|edge| { from: Node(edge.from), to: Node(edge.to) }),
			edge_labels: indexed.labels.keep_if(|label| label.placement == Center).map(|label| { edge: label.edge, width: label.width, height: label.height }),
			end_labels: indexed.labels.keep_oks(
				|label| match label.placement {
					Near(endpoint) => Ok({ edge: label.edge, endpoint, width: label.width, height: label.height })
					Center => Err(Skip)
				},
			),
		}
		spacing = {
			..Layered.default_grouped_settings.spacing,
			node_node: 24.0,
			node_node_between_layers: 44.0,
			edge_node_between_layers: 16.0,
		}
		settings = { ..Layered.default_grouped_settings, direction: if (props.direction == TopDown) Down else Right, spacing }
		result = match Layered.layout_grouped(input, settings, Layered.default_grouped_run) {
			Ok(value) => value
			Err(_) => return Err(Unsatisfiable($order.drop_first(1)))
		}
		var $regions = []
		for key in $order.drop_first(1) {
			group = $groups.get(key) ? |_| MissingOwner(key)
			box = result.groups.get($regions.len() + 1) ? |_| MissingOwner(key)
			$regions = $regions.append({ key, label: group.label, rect: { x: box.x, y: box.y, w: box.width, h: box.height } })
		}
		# The grouped solver returns centre and port captions in separate
		# arrays. Restore declaration order before checking for collisions.
		var $centres = 0.U64
		var $ends = 0.U64
		var $anchors = []
		for label in indexed.labels {
			match label.placement {
				Center => {
					anchor = result.label_anchors.get($centres) ? |_| TooLarge
					$anchors = $anchors.append(anchor)
					$centres = $centres + 1
				}
				Near(_) => {
					end = result.end_label_placements.get($ends) ? |_| TooLarge
					$anchors = $anchors.append(end.point)
					$ends = $ends + 1
				}
			}
		}
		drawing = assemble(indexed, { layout: result.layout, labels: $anchors, backwards: result.backward_edges, groups: $regions, warnings: [] })?
		# Move the nested layout as a unit. Several anchors can agree, but a
		# conflicting pin must never push a card outside its containing team.
		var $offset = None
		for pin in indexed.pins {
			position = result.layout.positions.get(pin.node) ? |_| Unsatisfiable(indexed.constraints)
			delta = { x: pin.x - position.x, y: pin.y - position.y }
			match $offset {
				None => {
					$offset = At(delta)
				}
				At(previous) if (previous.x - delta.x).abs() > 0.00001 or (previous.y - delta.y).abs() > 0.00001 => return Err(Unsatisfiable(indexed.constraints))
				_ => {}
			}
		}
		match $offset {
			None => Ok(drawing)
			At(offset) => Ok({ ..drawing, origin: { x: drawing.origin.x + offset.x, y: drawing.origin.y + offset.y } })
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

labels_for : DiagramGraph.Edge -> List({ text : Str, placement : [Center, Near([From, To])] })
labels_for = |edge| {
	if edge.label.is_empty() and edge.output_label.is_empty() and edge.input_label.is_empty() {
		return []
	}
	[{ text: edge.label, placement: Center }, { text: edge.output_label, placement: Near(From) }, { text: edge.input_label, placement: Near(To) }].drop_if(|c| c.text.is_empty())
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
		for caption in labels_for(link) {
			width = caption.text.to_utf8().len().to_f64() * 7.5 + 10.0
			if width > 8192 {
				return Err(BadMetrics(link.key))
			}
			$labels = $labels.append({ edge, width, height: 18.0, placement: caption.placement })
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
		prior = $out.get(key) ?? []
		$out = $out.remove(key)
		$out = $out.insert(key, prior.append(neighbour))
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
	# Use fine cells for ordinary diagrams. Scale them for distant pins
	# so one connector spans a bounded number of cells in world space.
	cell = (bounds.width.max(bounds.height) / 2048).max(128)
	var $rects = Bounds.empty(cell)
	for vertex in indexed.model.nodes {
		i = $cards.len()
		size = indexed.graph.nodes.get(i) ? |_| MissingNode(vertex.key)
		center = local(raw.layout.positions.get(i) ? |_| MissingNode(vertex.key))
		rect = { x: center.x - size.width * 0.5, y: center.y - size.height * 0.5, w: size.width, h: size.height }
		if Bounds.blocked($rects, rect, All) {
			return Err(Collision(vertex.key))
		}
		$cards = $cards.append({ vertex, rect })
		$rects = Bounds.insert($rects, rect, vertex.key)
	}
	var $warnings = raw.warnings
	var $routes = []
	backwards = raw.backwards.fold(Set.empty(), |set, index| set.insert(index))
	var $obstacles = Bounds.empty(cell)
	for edge in indexed.model.edges {
		idx = $routes.len()
		wire = raw.layout.routes.get(idx) ? |_| InvalidPort(edge.key)
		# All layout calls request rectilinear routes.
		pts = match wire {
			Line(a, b) => [local(a), local(b)]
			Polyline(points) => points.map(local)
			Curves(_) => return Err(InvalidPort(edge.key))
		}
		var $blocked = pts.len() < 2
		var $step = 1.U64
		while $step < pts.len() {
			a = pts.get($step - 1) ? |_| InvalidPort(edge.key)
			b = pts.get($step) ? |_| InvalidPort(edge.key)
			# Reserve half the active stroke and a minimum separation.
			segment = { x: a.x.min(b.x) - 2, y: a.y.min(b.y) - 2, w: (b.x - a.x).abs() + 4, h: (b.y - a.y).abs() + 4 }
			if Bounds.blocked($rects, segment, Except(edge.source, edge.target)) {
				$blocked = Bool.True
			}
			if !indexed.labels.is_empty() {
				$obstacles = Bounds.insert($obstacles, segment, edge.key)
			}
			$step = $step + 1
		}
		if $blocked {
			$warnings = $warnings.append(Reroute(edge.key))
		}

		$routes = $routes.append({ edge, points: if ($blocked) [] else pts, feedback: edge.kind == Feedback or (edge.kind == Flow and (edge.source == edge.target or backwards.contains(idx))) })
	}
	# Reserve captions only after all routes are known. Test above and below
	# the line, then on either side. Keep unplaceable text in the table.
	var $label_index = 0.U64
	var $links = []
	for route_row in $routes {
		edge = route_row.edge
		var $caption = Unlabelled
		var $port_labels = []
		var $missing = Bool.False
		for segment in labels_for(edge) {
			anchor = local(raw.labels.get($label_index) ? |_| InvalidPort(edge.key))
			label = indexed.labels.get($label_index) ? |_| InvalidPort(edge.key)
			$label_index = $label_index + 1
			dx = label.width * 0.5 + 4
			dy = label.height * 0.5 + 4
			candidates = [{ x: anchor.x, y: anchor.y - dy }, { x: anchor.x, y: anchor.y + dy }, { x: anchor.x - dx, y: anchor.y }, { x: anchor.x + dx, y: anchor.y }, anchor]
			var $placed = InTable
			if !route_row.points.is_empty() {
				for pos in candidates {
					box = { x: pos.x - label.width * 0.5, y: pos.y - label.height * 0.5, w: label.width, h: label.height }
					if box.x >= 0 and box.y >= 0 and box.x + box.w <= bounds.width + 24 and box.y + box.h <= bounds.height + 24 and !Bounds.blocked($rects, box, All) and !Bounds.blocked($obstacles, box, All) {
						$placed = At(pos)
						$obstacles = Bounds.insert($obstacles, box, edge.key)
						break
					}
				}
			}
			if $placed == InTable {
				$missing = Bool.True
			}
			match (segment.placement, $placed) {
				(Center, location) => {
					$caption = location
				}
				(Near(_), At(point)) => {
					$port_labels = $port_labels.append({ text: segment.text, at: point })
				}
				_ => {}
			}
		}
		if $missing {
			$warnings = $warnings.append(LabelInTable(edge.key))
		}
		$links = $links.append({ edge, points: route_row.points, feedback: route_row.feedback, caption: $caption, port_labels: $port_labels })
	}
	groups = raw.groups.map(
		|group| {
			rect = group.rect
			{ ..group, rect: { ..rect, x: rect.x - origin.x, y: rect.y - origin.y } }
		},
	)
	Ok({ cards: $cards, links: $links, groups, origin, width: bounds.width + 24.0, height: bounds.height + 24.0, warnings: $warnings })
}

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

## Every ordering constraint goes from a smaller input index to a larger
## one. Propagate right-hand limits from pinned successors backwards, then
## place each step after its predecessors. Feedback adds no constraints.
lane_positions : Indexed, List(F64), Dict(U64, List(U64)) -> Try(List(DiagramLayout.Point), DiagramGraph.Error)
lane_positions = |indexed, levels, incoming| {
	var $limits = Dict.empty()
	for pin in indexed.pins {
		$limits = $limits.insert(pin.node, pin.x)
	}
	var $i = levels.len()
	while $i > 0 and !$limits.is_empty() {
		$i = $i - 1
		match $limits.get($i) {
			Err(_) => {}
			Ok(x) => {
				for prior in incoming.get($i) ?? [] {
					bound = x - row_gap(indexed.graph, { first: prior, second: $i })
					$limits = $limits.insert(prior, bound.min($limits.get(prior) ?? bound))
				}
			}
		}
	}
	var $positions = []
	for vertex in indexed.model.nodes {
		i = $positions.len()
		y = levels.get(i) ?? crash "lane_positions: every step has an owner"
		var $x = (0.F64).min($limits.get(i) ?? 0)
		for prior in incoming.get(i) ?? [] {
			position = $positions.get(prior) ?? crash "lane_positions: dependencies precede the step"
			$x = $x.max(position.x + row_gap(indexed.graph, { first: prior, second: i }))
		}
		match vertex.position {
			Pinned(point) => {
				if point.y != y or point.x + 0.00001 < $x {
					return Err(Unsatisfiable(indexed.constraints))
				}
				$x = point.x
			}
			_ => {}
		}
		$positions = $positions.append({ x: $x, y })
	}
	Ok($positions)
}

row_gap : Compact, { first : U64, second : U64 } -> F64
row_gap = |graph, { first, second }| {
	width = |i| graph.nodes.get(i).map_ok(|size| size.width) ?? 0.0
	(width(first) + width(second)) * 0.5 + 72.0
}

complete_hints : Indexed -> List(DiagramLayout.Point)
complete_hints = |indexed| if indexed.graph.nodes.len() == indexed.hints.len() {
	indexed.hints.map(|point| { x: point.x, y: point.y })
} else {
	[]
}

route : Indexed, List(DiagramLayout.Point) -> Try(Route.Result, DiagramGraph.Error)
route = |indexed, positions| {
	input = { ..Route.default_input, graph: indexed.graph, positions, attachments: indexed.attachments, edge_labels: indexed.labels }
	match Route.layout(input, { ..Route.default_settings, max_sweeps: 2 }) {
		Ok(result) => Ok(result)
		Err(_) => Err(Unsatisfiable(indexed.constraints))
	}
}

## Owners share a lane and the retry points left.
expect {
	nodes = chain.nodes.map(|node| { ..node, owner: if (node.key == "a") "A" else "B" })
	match DiagramGraph.swimlanes({ ..chain, nodes }) {
		Err(_) => Bool.False
		Ok(result) => match result.cards {
			[a, b, c] => result.groups.len() == 2 and a.rect.y < b.rect.y and b.rect.y == c.rect.y and c.rect.x > b.rect.x and result.links.all(|edge| edge.points.len() >= 2)
			_ => Bool.False
		}
	}
}

## A fully collapsed owner keeps incoming edges and hides internal retries.
expect {
	nodes = chain.nodes.map(|node| { ..node, owner: if (node.key == "a") "A" else "B" })
	match DiagramGraph.collapse({ ..chain, nodes }, ["B"]) {
		Ok(result) => result.nodes.map(|node| node.key) == ["a", "B"] and result.edges.map(|link| link.target) == ["B"]
		Err(_) => Bool.False
	}
}

## Fixed seeds yield stable network placements.
expect {
	network = { ..chain, edges: chain.edges.take_first(2) }
	placed = DiagramGraph.network(network, { seed: 8, iterations: 12 })
	placed.is_ok() and placed == DiagramGraph.network(network, { seed: 8, iterations: 12 })
}

## Nested group bounds include their children's measured cards.
expect {
	nodes = chain.nodes.map(|node| { ..node, owner: if (node.key == "a") "hub" else "stock" })
	graph = { nodes, edges: [DiagramGraph.Edge.{ key: "load", source: "a", target: "b" }, DiagramGraph.Edge.{ key: "check", source: "b", target: "c" }] }
	match DiagramGraph.architecture(graph, { direction: LeftToRight, groups: [{ key: "hub", label: "Hub" }, { key: "stock", label: "Stock", parent: Parent("hub") }] }) {
		Err(_) => Bool.False
		Ok(result) => match result.groups {
			[outer, inner] => outer.rect.x <= inner.rect.x and outer.rect.x + outer.rect.w >= inner.rect.x + inner.rect.w
				and result.cards.all(|card| card.rect.y >= outer.rect.y and card.rect.y + card.rect.h <= outer.rect.y + outer.rect.h)
			_ => Bool.False
		}
	}
}

## A dotted reporting line does not create another employee.
expect {
	props = DiagramLayout.TreeProps.{
		root: "hq",
		direction: TopDown,
		nodes: [
			{ key: "hq", label: "HQ" },
			{ key: "sales", label: "Sales", parent: Parent("hq") },
			{ key: "rep", label: "Rep", parent: Parent("sales") },
			{ key: "ops", label: "Ops", parent: Parent("hq") },
		],
	}
	links = [{ key: "field", employee: "rep", manager: "ops", label: "Field" }]
	match (DiagramGraph.reporting(props, links), DiagramGraph.reporting({ ..props, collapsed: ["sales"] }, links)) {
		(Ok(full), Ok(folded)) => full.cards.len() == 4 and full.links.len() == 4 and full.links.any(|l| l.edge.kind == Secondary and l.edge.label == "Field") and folded.cards.len() == 3 and folded.links.len() == 2
		_ => Bool.False
	}
}

## A grouped pin anchors the complete architecture in world coordinates.
expect {
	graph = { nodes: [DiagramGraph.Vertex.{ key: "a", label: "Store", owner: "site", position: Pinned({ x: 125, y: 25 }) }], edges: [] }
	match DiagramGraph.architecture(graph, { groups: [{ key: "site", label: "Site" }], direction: TopDown }) {
		Ok(result) => result.cards.all(|card| card.rect.x + card.rect.w * 0.5 + result.origin.x == 125 and card.rect.y + card.rect.h * 0.5 + result.origin.y == 25)
		Err(_) => Bool.False
	}
}

## Return a walk of connected tasks, rather than an unordered component.
expect {
	linked = { ..chain, edges: chain.edges.append({ key: "return", source: "c", target: "a" }) }
	DiagramGraph.cycle(linked) == Ok(Cycle(["b", "c", "b"]))
		and DiagramGraph.cycle({ ..chain, edges: chain.edges.take_first(2) }) == Ok(Acyclic)
		and DiagramGraph.cycle({ ..chain, edges: [{ key: "retry", source: "b", target: "b" }] }) == Ok(Cycle(["b", "b"]))
}

## A self transition must return to its source and remain visible.
expect {
	input : DiagramGraph.Input
	input = { nodes: [{ key: "held", label: "Held", role: State }], edges: [{ key: "retry", source: "held", target: "held", kind: Feedback, label: "Recheck" }] }
	match DiagramGraph.directed(input, LeftToRight) {
		Ok(graph) => graph.links.all(|link| link.points.len() >= 4 and link.feedback)
		Err(_) => Bool.False
	}
}

## Hidden primary links still reserve their keys. A folded employee
## cannot introduce a conflict when the branch is next expanded.
expect {
	props = DiagramLayout.TreeProps.{
		root: "boss",
		collapsed: ["boss"],
		nodes: [
			{ key: "boss", label: "HQ" },
			{ key: "sales", label: "Sales", parent: Parent("boss") },
		],
	}
	DiagramGraph.reporting(props, [{ key: "reports-to/sales", employee: "sales", manager: "boss", label: "Dotted" }]) == Err(DuplicateKey("reports-to/sales"))
}

## Nested container cycles must be diagnosed before layout.
expect {
	input : DiagramGraph.Input
	input = { nodes: [{ key: "agent", label: "A", owner: "ops" }], edges: [] }
	DiagramGraph.architecture(input, { groups: [{ key: "ops", label: "Ops", parent: Parent("division") }, { key: "division", label: "Division", parent: Parent("ops") }], direction: TopDown }) == Err(Cycle(["ops", "division", "ops"]))
}

## Keep the distinction between dotted links and genuine feedback in lanes.
expect {
	graph : DiagramGraph.Input
	graph = { nodes: [{ key: "a", label: "A", owner: "HQ" }, { key: "b", label: "B", owner: "HQ" }], edges: [{ key: "observer", source: "a", target: "b", kind: Secondary }] }
	match DiagramGraph.swimlanes(graph) {
		Ok(layout) => layout.links.all(|edge| !edge.feedback)
		Err(_) => Bool.False
	}
}

## The order of sibling containers need not match the node order. Each
## measured card must remain inside the innermost named owner.
expect {
	graph : DiagramGraph.Input
	graph = {
		nodes: [
			{ key: "store", label: "Store", owner: "outside" },
			{ key: "ship", label: "Dispatch", owner: "truck" },
			{ key: "stock", label: "Count", owner: "shelf" },
		],
		edges: [{ key: "order", source: "store", target: "stock" }, { key: "pack", source: "stock", target: "ship" }, { key: "retry", source: "ship", target: "stock", kind: Feedback }],
	}
	groups = [
		DiagramGraph.Container.{ key: "shelf", parent: Parent("warehouse"), label: "Stock" },
		{ key: "inside", label: "Fulfilment" },
		{ key: "warehouse", label: "Warehouse", parent: Parent("inside") },
		{ key: "truck", label: "Dispatch", parent: Parent("inside") },
		{ key: "outside", label: "Sales" },
	]
	match DiagramGraph.architecture(graph, { groups, direction: LeftToRight }) {
		Ok(layout) => layout.groups.len() == 5 and layout.links.any(|link| link.edge.key == "retry" and link.feedback)
			and layout.cards.all(
				|card| match layout.groups.find_first(|group| group.key == card.vertex.owner) {
					Err(_) => Bool.False
					Ok(owner) => card.rect.x >= owner.rect.x and card.rect.y >= owner.rect.y
						and card.rect.x + card.rect.w <= owner.rect.x + owner.rect.w and card.rect.y + card.rect.h <= owner.rect.y + owner.rect.h
				},
			)
		Err(_) => Bool.False
	}
}

## An obstacle between fixed ports must never be crossed silently.
expect {
	graph : DiagramGraph.Input
	graph = { nodes: [{ key: "a", label: "Intake", position: Pinned({ x: 0, y: 50 }) }, { key: "b", label: "Stock", position: Pinned({ x: 200, y: 50 }) }, { key: "c", label: "Send", position: Pinned({ x: 400, y: 50 }) }], edges: [{ key: "notify", source: "a", target: "c", output: Fixed({ side: Right, offset: 0.5 }), input: On(Left), label: "Notify" }] }
	match DiagramGraph.manual(graph) {
		Ok(layout) => match layout.links {
			[link] => (link.points.len() >= 4 or (link.points.is_empty() and layout.warnings.contains(Reroute("notify")))) and (link.caption != InTable or layout.warnings.contains(LabelInTable("notify")))
			_ => Bool.False
		}
		Err(_) => Bool.False
	}
}

## A conflicting pin still leaves a readable team list. An unobserved
## step and a zero wait have different meanings.
expect {
	graph : DiagramGraph.Input
	graph = {
		nodes: [
			{ key: "check", label: "Check", owner: "Ops", position: Pinned({ x: 0, y: 0 }) },
			{ key: "call", label: "Call", owner: "Sales", position: Pinned({ x: 0, y: 0 }) },
			{ key: "send", label: "Send", owner: "Ops" },
		],
		edges: [],
	}
	waits = [{ key: "check", ms: 0.U64 }, { key: "send", ms: 15.U64 }]
	DiagramGraph.swimlanes(graph).is_err()
		and DiagramGraph.owner_steps(graph, [{ key: "unknown", ms: 1 }]) == Err(MissingNode("unknown"))
		and DiagramGraph.owner_steps(graph, waits.concat(waits)) == Err(DuplicateKey("check"))
		and match DiagramGraph.owner_steps(graph, waits) {
			Ok([ops, sales]) => ops.steps.map(|step| (step.vertex.key, step.wait, step.longest)) == [("check", Observed(0), Bool.False), ("send", Observed(15), Bool.True)]
				and sales.steps.map(|step| step.wait) == [Missing]
			_ => Bool.False
		}
}

## Keep centre, source and target captions associated with the correct link.
## A label without enough room still has a table entry and a diagnostic.
expect {
	link = DiagramGraph.Edge.{ key: "move", source: "a", target: "b", label: "Reserve", output_label: "Accepted", input_label: "Pending" }
	graph = { nodes: [DiagramGraph.Vertex.{ key: "a", label: "A", owner: "sales", position: Pinned({ x: 0, y: 50 }) }, DiagramGraph.Vertex.{ key: "b", label: "B", owner: "ops", position: Pinned({ x: 500, y: 50 }) }], edges: [link] }
	layered = { ..graph, nodes: graph.nodes.map(|n| { ..n, position: Automatic }) }
	match (DiagramGraph.manual(graph), DiagramGraph.architecture(layered, { groups: [{ key: "sales", label: "Sales" }, { key: "ops", label: "Ops" }], direction: LeftToRight })) {
		(Ok(manual), Ok(grouped)) => manual.links.all(|edge| edge.port_labels.map(|label| label.text) == ["Accepted", "Pending"])
			and grouped.links.all(|edge| edge.port_labels.len() == 2 or grouped.warnings.contains(LabelInTable(edge.edge.key)))
		_ => Bool.False
	}
}

## A deadline pinned to the left of the origin pulls its predecessors
## left as well. Two pins closer than the measured clearance conflict.
expect {
	final = DiagramGraph.Vertex.{ key: "done", label: "Done", owner: "Ops", position: Pinned({ x: -20, y: 70 }) }
	input : DiagramGraph.Input
	input = {
		nodes: [{ key: "a", label: "Start", owner: "Ops" }, { key: "b", label: "Middle", owner: "Ops" }, final],
		edges: [],
	}
	indexed = index_graph(input)?
	before = Dict.from_list([(1.U64, [0.U64]), (2, [1])])
	levels = [70.F64, 70, 70]
	placed = lane_positions(indexed, levels, before)?
	first = DiagramGraph.Vertex.{ key: "a", label: "Start", owner: "Ops", position: Pinned({ x: -21, y: 70 }) }
	conflict = index_graph({ ..input, nodes: input.nodes.set(0, first)? })?
	match placed {
		[a, b, c] => c.x == -20 and c.y == 70 and b.x + row_gap(indexed.graph, { first: 1, second: 2 }) <= c.x and a.x + row_gap(indexed.graph, { first: 0, second: 1 }) <= b.x and lane_positions(conflict, levels, before).is_err()
		_ => Bool.False
	}
}
