import DiagramBounds as Bounds
import DiagramLayout
import DiagramStrategy
import DiagramSchedule
import DiagramGraph
import DiagramState
import Signals
import Tea
import Viz
import Charts

## Diagrams turn business keys and relationships into a shared vector plan.
##
## **When to use:** Show how services, roles, phases or financial drivers relate.
## **Where to start:** Pass a root and an ordered list of nodes to `Diagrams.tree`.
## Mount the returned plan with `Viz.view` or export it with `Viz.svg`.
Diagrams := [].{

	## Pure placement, graph analysis and logical focus navigation.
	Layout : DiagramLayout

	## Position and route graph edges by business key.
	Graph : DiagramGraph

	## Invalid keys, relationships or constraints. A cycle includes its first
	## key again at the end so the offending link is explicit.
	Error : DiagramLayout.Error

	## Signal-context display properties for [Diagrams.signals_view].
	Props(ctx) : Viz.Props(ctx)

	## TEA display properties for [Diagrams.tea_view].
	TeaProps(msg) : Viz.TeaProps(msg)

	## Render a diagram plan inside a Signals UI view.
	signals_view : Props(ctx) -> Signals.Elem(ctx)
	signals_view = Viz.signals_view

	## Render a diagram plan inside a TEA `view`.
	tea_view : Viz.Plan, TeaProps(msg) -> Tea.View(msg)
	tea_view = Viz.tea_view

	## Input to a driver, issue or organisation tree. Each node has one
	## stable key and at most one primary parent. Set `detail` to a formatted
	## amount, owner or observation. `relation` names its role in the parent.
	TreeProps := {
		title : Str,
		root : Str,
		nodes : List(DiagramLayout.Node),
		direction : DiagramLayout.Direction ?? LeftToRight,
		collapsed : List(Str) ?? [],
		revision : U64 ?? 0,
	}

	## Fold branches by key. Rows and selectable cards follow the same
	## depth-first reading order. The caller supplies amounts and totals
	## from the full model, independent of which branches are visible.
	tree : TreeProps -> Try(Viz.Plan, Error)
	tree = |props| {
		layout = DiagramLayout.tree({
			root: props.root,
			nodes: props.nodes,
			direction: props.direction,
			collapsed: props.collapsed,
		})?
		marks = layout.connectors.map(|edge| path_mark(edge.points, { token: "@viz.axis" }))
		var $marks = marks
		var $rows = []
		for branch in layout.branches {
			node = branch.node
			relation = match node.relation {
				Topic => ""
				Add => "+"
				Subtract => "−"
				Multiply => "×"
				Divide => "÷"
				ReportsTo => "Reports to"
			}
			owner = match node.parent {
				Root => ""
				Parent(key) => key
			}
			state = match branch.disclosure {
				Open => "Expanded"
				Closed => "Collapsed"
				Leaf => "Leaf"
			}
			label = if relation.is_empty() or node.relation == ReportsTo {
				node.label
			} else {
				"${relation} ${node.label}"
			}
			text = if branch.disclosure == Closed {
				"+ ${label}"
			} else {
				label
			}
			description = Str.join_with([node.label, node.detail, relation, owner, state].drop_if(Str.is_empty), ", ")
			$marks = card_marks(
				$marks,
				{
					key: node.key,
					label: text,
					detail: node.detail,
					description,
					rect: branch.rect,
					token: if (branch.depth == 0) "@viz.1*0.28" else "@viz.1*0.11",
					inset_left: 0.0,
				},
			)
			$rows = $rows.append(Viz.Row.{ key: node.key, label: node.label, cells: [owner, relation, node.detail, state] })
		}
		Ok(
			Viz.Plan.{
				title: props.title,
				width: layout.width.to_f32_wrap(),
				height: layout.height.to_f32_wrap(),
				revision: props.revision,
				description: "Hierarchy in outline order",
				marks: $marks,
				rows: $rows,
				columns: ["Parent", "Relationship", "Detail", "Branch"],
			},
		)
	}

	## Organisations grow downwards by default. Reserve the `reports-to/`
	## key prefix for primary reporting lines.
	OrganisationProps := { title : Str, root : Str, nodes : List(DiagramLayout.Node), secondary : List(DiagramGraph.ReportingLink) ?? [], collapsed : List(Str) ?? [], direction : DiagramLayout.Direction ?? TopDown, revision : U64 ?? 0 }

	## Draw the primary hierarchy and overlay dashed secondary links. The table lists people before links.
	## A secondary link naming an unknown person returns `MissingNode`.
	organisation : OrganisationProps -> Try(Viz.Plan, Error)
	organisation = |props| {
		layout = DiagramGraph.reporting({ root: props.root, nodes: props.nodes, direction: props.direction, collapsed: props.collapsed }, props.secondary)?
		graph = drawing(layout, { title: props.title, revision: props.revision })
		rows = graph.rows.map_with_index(
			|row, index| match layout.cards.get(index) {
				Ok(card) => { ..row, cells: ["Employee", card.vertex.owner, card.vertex.detail] }
				Err(_) => row
			},
		)
		Ok({ ..graph, rows, description: "${layout.cards.len().to_str()} visible people. Dashed lines show secondary reporting relationships.", columns: ["Role", "Manager", "Detail"] })
	}

	## A threshold belongs to the upper interval. The range is closed at
	## both ends, including a threshold set to the maximum.
	Axis : { label : Str, min : F64, max : F64, threshold : F64 }

	## Use the same key for the plotted point and the row it represents.
	Candidate : { key : Str, label : Str, x : F64, y : F64 }

	## The first half names the x band and the second names the y band. A value on a threshold counts as high.
	Quadrant : [LowLow, LowHigh, HighLow, HighHigh]

	## Set a threshold for each axis. Use `Measured` for observations or keep `Judgement` for assessments.
	QuadrantProps := {
		title : Str,
		items : List(Candidate),
		x_axis : Axis,
		y_axis : Axis,
		width : F32 ?? 600.0,
		height : F32 ?? 340.0,
		revision : U64 ?? 0,
		basis : [Judgement, Measured] ?? Judgement,
	}

	## Use this classification in a linked filter as well as the diagram.
	quadrant : Candidate, { x_axis : Axis, y_axis : Axis } -> Try(Quadrant, Error)
	quadrant = |candidate, axes| {
		if !valid_axis(axes.x_axis) {
			return Err(InvalidAxis(axes.x_axis.label))
		}
		if !valid_axis(axes.y_axis) {
			return Err(InvalidAxis(axes.y_axis.label))
		}
		if candidate.key.is_empty() {
			return Err(EmptyKey)
		}
		if !candidate.x.is_finite() or !candidate.y.is_finite()
			or candidate.x < axes.x_axis.min or candidate.x > axes.x_axis.max
			or candidate.y < axes.y_axis.min or candidate.y > axes.y_axis.max {
			return Err(OutOfRange(candidate.key))
		}
		Ok(
			match (candidate.x >= axes.x_axis.threshold, candidate.y >= axes.y_axis.threshold) {
				(Bool.True, Bool.True) => HighHigh
				(Bool.True, Bool.False) => HighLow
				(Bool.False, Bool.True) => LowHigh
				(Bool.False, Bool.False) => LowLow
			},
		)
	}

	## Plot assessments against two explicit decision thresholds. The y
	## scale increases upward. Coincident points keep independent rows.
	quadrants : QuadrantProps -> Try(Viz.Plan, Error)
	quadrants = |props| {
		if !props.width.is_finite() or props.width < 220 or props.width > 32768 or !props.height.is_finite() or props.height < 160 or props.height > 32768 {
			return Err(BadMetrics(props.title))
		}
		if props.items.len() > 4096 {
			return Err(TooLarge)
		}
		x_axis = props.x_axis
		y_axis = props.y_axis
		if !valid_axis(x_axis) {
			return Err(InvalidAxis(x_axis.label))
		}
		if !valid_axis(y_axis) {
			return Err(InvalidAxis(y_axis.label))
		}
		left = 58.F32
		right = props.width - 24.F32
		top = 36.F32
		bottom = props.height - 48.F32
		x_position = |v| left + (right - left) * ((v - x_axis.min) / (x_axis.max - x_axis.min)).to_f32_wrap()
		y_position = |v| bottom - (bottom - top) * ((v - y_axis.min) / (y_axis.max - y_axis.min)).to_f32_wrap()
		xt = x_position(x_axis.threshold)
		yt = y_position(y_axis.threshold)
		basis = match props.basis {
			Judgement => "Judgement"
			Measured => "Measured"
		}
		count = props.items.len()
		var $marks = List.with_capacity(7 + 2 * count).concat([
			Viz.Mark.{ shape: Line([{ x: left, y: top }, { x: left, y: bottom }, { x: right, y: bottom }]), token: "@viz.axis" },
			Viz.Mark.{ shape: Line([{ x: xt, y: top }, { x: xt, y: bottom }]), token: "@viz.axis", dash: [4.0, 4.0] },
			Viz.Mark.{ shape: Line([{ x: left, y: yt }, { x: right, y: yt }]), token: "@viz.axis", dash: [4.0, 4.0] },
			Viz.Mark.{ shape: Text({ x: left, y: 12.0, anchor: Left, text: "↑ ${y_axis.label} · ${basis}" }), token: "@viz.label" },
			Viz.Mark.{ shape: Text({ x: left - 12.0, y: yt, anchor: Right, text: y_axis.threshold.to_str() }), token: "@viz.label" },
			Viz.Mark.{ shape: Text({ x: xt, y: bottom + 15.0, text: x_axis.threshold.to_str() }), token: "@viz.label" },
			Viz.Mark.{ shape: Text({ x: (left + right) * 0.5, y: props.height - 10.0, text: "${x_axis.label} →" }), token: "@viz.label" },
		])
		var $rows = List.with_capacity(count)
		var $seen = Set.empty()
		# A point and its label usually touch four cells between them.
		# Larger labels still extend the index as needed.
		var $boxes = Bounds.with_capacity(32, 4 * count)
		var $occupied = Set.empty()
		var $issues = []
		for item in props.items {
			if $seen.contains(item.key) {
				return Err(DuplicateKey(item.key))
			}
			$seen = $seen.insert(item.key)
			section = quadrant(item, { x_axis, y_axis })?
			x = x_position(item.x)
			y = y_position(item.y)
			group = match section {
				HighHigh => { token: "@viz.1", label: "High / High" }
				HighLow => { token: "@viz.2", label: "High / Low" }
				LowHigh => { token: "@viz.3", label: "Low / High" }
				LowLow => { token: "@viz.4", label: "Low / Low" }
			}
			x_text = item.x.to_str()
			y_text = item.y.to_str()
			description = "${item.label}, ${x_axis.label} ${x_text}, ${y_axis.label} ${y_text}, ${group.label}"
			$marks = $marks.append(Viz.Mark.{ key: item.key, label: description, shape: Dot({ x, y, r: 5.0 }), token: group.token })
			$rows = $rows.append(Viz.Row.{ key: item.key, label: item.label, cells: [x_text, y_text, group.label] })
			rect = Viz.Rect.{ x: x - 6.0, y: y - 6.0, w: 12.0, h: 12.0 }
			# Coincident scores keep separate marks and table entries. Only
			# one copy of their footprint is needed for label placement.
			location = (x.to_bits(), y.to_bits())
			duplicate = $occupied.contains(location)
			if duplicate or Bounds.blocked($boxes, obstacle(rect), All) {
				$issues = $issues.append(Viz.Issue.{ key: item.key, code: "overlap", message: "Candidates overlap. Use the table for individual values." })
			}
			if !duplicate {
				$boxes = Bounds.insert($boxes, obstacle(rect), item.key)
				$occupied = $occupied.insert(location)
			}
		}
		for item in props.items {
			x = x_position(item.x)
			y = y_position(item.y)
			w = item.label.to_utf8().len().to_f32() * 8.0
			h = 18.F32
			candidates = [
				Viz.Rect.{ x: x + 9.0, y: y - h * 0.5, w, h },
				Viz.Rect.{ x: x - w - 9.0, y: y - h * 0.5, w, h },
				Viz.Rect.{ x: x - 0.5 * w, y: y - h - 9.0, w, h },
				Viz.Rect.{ x: x - 0.5 * w, y: y + 9.0, w, h },
			]
			match candidates.find_first(
				|box|
					box.x >= left and box.x + w <= right and box.y >= top and box.y + h <= bottom
						and !Bounds.blocked($boxes, obstacle(box), All),
			) {
				Ok(box) => {
					$marks = $marks.append(Viz.Mark.{ shape: Text({ x: box.x, y: box.y + 0.5 * h, text: item.label, anchor: Left }), token: "@viz.label" })
					$boxes = Bounds.insert($boxes, obstacle(box), item.key)
				}
				Err(_) => {
					$issues = $issues.append(Viz.Issue.{ key: item.key, code: "table-label", message: "Read this label in the table." })
				}
			}
		}
		Ok(
			Viz.Plan.{ title: props.title, description: "${basis} thresholds. Values on a threshold count as high.", width: props.width, height: props.height, revision: props.revision, marks: $marks, columns: [x_axis.label, y_axis.label, "Quadrant"], rows: $rows, issues: $issues },
		)
	}

	## Draw a dependency graph, activity flow, state machine or organisation
	## with secondary reporting links. Cards may supply pins or order hints.
	## Explicit port offsets run from zero to one along the requested side.
	## Set output_label or input_label to name either end of a hand-off.
	DirectedProps := {
		title : Str,
		nodes : List(DiagramGraph.Vertex),
		edges : List(DiagramGraph.Edge),
		direction : DiagramLayout.Direction ?? LeftToRight,
		highlight : List(Str) ?? [],
		revision : U64 ?? 0,
	}

	## Place a directed graph, route its relationships and render one plan.
	directed : DirectedProps -> Try(Viz.Plan, Error)
	directed = |props| {
		result = DiagramGraph.directed({ nodes: props.nodes, edges: props.edges }, props.direction)?
		Ok(drawing(result, { title: props.title, highlight: props.highlight, revision: props.revision }))
	}

	## Highlight keys from an impact trace and keep the existing layout.
	DrawingProps := { title : Str, highlight : List(Str) ?? [], revision : U64 ?? 0 }

	## Call separately to highlight an impact trace without relaying out
	## the graph. A route with no clear path moves to the ordered table.
	drawing : DiagramGraph.Drawing, DrawingProps -> Viz.Plan
	drawing = |placed, props| {
		marked = props.highlight.fold(Set.empty(), |s, key| s.insert(key))
		var $marks = []
		var $rows = []
		for region in placed.groups {
			r = region.rect
			x = r.x.to_f32_wrap()
			y = r.y.to_f32_wrap()
			right = (r.x + r.w).to_f32_wrap()
			bottom = (r.y + r.h).to_f32_wrap()
			$marks = $marks.append(Viz.Mark.{ shape: Polygon([{ x, y }, { x: right, y }, { x: right, y: bottom }, { x, y: bottom }]), token: "@viz.1*0.05" })
				.append(Viz.Mark.{ shape: Line([{ x, y }, { x: right, y }, { x: right, y: bottom }, { x, y: bottom }, { x, y }]), token: "@viz.axis", stroke: 1.0 })
				.append(Viz.Mark.{ shape: Text({ x: x + 10.0, y: y + 13.0, text: region.label, anchor: Left }), token: "@viz.label" })
		}
		for station in placed.cards {
			vertex = station.vertex
			role = match vertex.role {
				Step => "Step"
				Decision => "Decision"
				Merge => "Merge"
				State => "State"
				Start => "Start"
				End => "End"
			}
			label = vertex.label
			selected = marked.contains(vertex.key)
			display = if selected {
				"> ${label}"
			} else {
				label
			}
			description = Str.join_with([role, vertex.label, vertex.detail, vertex.owner].drop_if(Str.is_empty), ", ")
			has_badge = vertex.role != Step
			$marks = card_marks($marks, { key: vertex.key, label: display, description, detail: vertex.detail, rect: station.rect, token: if (selected) "@viz.2*0.35" else "@viz.1*0.15", inset_left: if (has_badge) 18.0 else 0.0 })
			if has_badge {
				r = station.rect
				x = (r.x + 11.0).to_f32_wrap()
				y = (r.y + 11.0).to_f32_wrap()
				glyph = match vertex.role {
					Decision => Polygon([{ x: x - 5.0, y }, { x, y: y - 5.0 }, { x: x + 5.0, y }, { x, y: y + 5.0 }])
					Merge => Box(Viz.Rect.{ x: x - 4.0, y: y - 4.0, w: 8.0, h: 8.0 })
					_ => Dot({ x, y, r: 4.0 })
				}
				$marks = $marks.append(Viz.Mark.{ shape: glyph, token: "@viz.label" })
			}
			$rows = $rows.append(Viz.Row.{ key: vertex.key, label: vertex.label, cells: [role, vertex.owner, vertex.detail] })
		}
		names = placed.cards.fold(Dict.empty(), |dict, item| dict.insert(item.vertex.key, item.vertex.label))
		for link in placed.links {
			edge = link.edge
			marked_link = marked.contains(edge.key) or (marked.contains(edge.source) and marked.contains(edge.target))
			token = if link.feedback {
				"@viz.negative"
			} else if marked_link {
				"@viz.2"
			} else {
				"@viz.axis"
			}
			dash = if link.feedback {
				[5.F32, 3.F32]
			} else if edge.kind == Secondary {
				[2.F32, 3.F32]
			} else {
				[]
			}
			relation = if link.feedback {
				"Feedback"
			} else if edge.kind == Secondary {
				"Secondary"
			} else {
				"Flow"
			}
			source = names.get(edge.source) ?? edge.source
			target = names.get(edge.target) ?? edge.target
			detail = Str.join_with([edge.label, if (edge.output_label.is_empty()) "" else "Out · ${edge.output_label}", if (edge.input_label.is_empty()) "" else "In · ${edge.input_label}"].drop_if(Str.is_empty), " / ")
			description = Str.join_with([relation, source, "→", target, detail].drop_if(Str.is_empty), " ")
			if link.points.len() > 1 {
				route = path_mark(link.points, { token, stroke: if (marked_link) 3.0 else 1.6, dash })
				$marks = $marks.append({ ..route, key: edge.key, label: description })
				$marks = arrow($marks, { points: link.points, token })
			}
			captions = match link.caption {
				At(anchor) => link.port_labels.append({ text: edge.label, at: anchor })
				_ => link.port_labels
			}
			for caption in captions {
				x = caption.at.x.to_f32_wrap()
				y = caption.at.y.to_f32_wrap()
				width = caption.text.to_utf8().len().to_f32() * 7.5 + 10.0
				$marks = $marks.append(Viz.Mark.{ shape: Box({ x: x - width * 0.5, y: y - 9.0, w: width, h: 18.0 }), token: "@map.label.halo", key: edge.key, label: description })
					.append(Viz.Mark.{ shape: Text({ x, y, text: caption.text, size: 11.0 }), token: "@viz.label" })
			}
			$rows = $rows.append(Viz.Row.{ key: edge.key, label: "${source} → ${target}", cells: [relation, "", detail] })
		}
		issues = placed.warnings.map(
			|warning| match warning {
				Reroute(key) => Viz.Issue.{ key, code: "path-in-table", message: "A card blocks the route. Read the link in the table." }
				LabelInTable(key) => Viz.Issue.{ key, code: "label-in-table", message: "The link label moved to the table." }
				IterationLimit => Viz.Issue.{ code: "iteration-limit", message: "The layout reached its iteration budget." }
			},
		)
		Viz.Plan.{ title: props.title, width: placed.width.to_f32_wrap(), height: placed.height.to_f32_wrap(), revision: props.revision, description: "${placed.cards.len().to_str()} steps and ${placed.links.len().to_str()} links. Dashed arrows show return paths or secondary relationships.", rows: $rows, columns: ["Role", "Owner", "Detail"], marks: $marks, issues }
	}

	## Supply waits in milliseconds to group rows by team and highlight
	## every tie for the longest positive wait.
	SwimlaneProps := {
		title : Str,
		nodes : List(DiagramGraph.Vertex),
		edges : List(DiagramGraph.Edge),
		highlight : List(Str) ?? [],
		waits : List(DiagramGraph.Wait) ?? [],
		revision : U64 ?? 0,
	}

	## Arrange steps by owner in order of first appearance. A step without an owner returns `MissingOwner`.
	## If placement fails, `Graph.owner_steps` can still supply the ordered list.
	swimlanes : SwimlaneProps -> Try(Viz.Plan, Error)
	swimlanes = |props| {
		graph = { nodes: props.nodes, edges: props.edges }
		result = DiagramGraph.swimlanes(graph)?
		if props.waits.is_empty() {
			return Ok(drawing(result, { title: props.title, highlight: props.highlight, revision: props.revision }))
		}
		groups = DiagramGraph.owner_steps(graph, props.waits)?
		steps = groups.join_map(|group| group.steps)
		delays = steps.keep_if(|step| step.longest)
		keys = delays.map(|step| step.vertex.key)
		plan = drawing(result, { title: props.title, highlight: props.highlight.concat(keys), revision: props.revision })
		by_key = plan.rows.fold(Dict.empty(), |dict, row| dict.insert(row.key, row))
		var $rows = []
		for step in steps {
			key = step.vertex.key
			row = by_key.get(key) ? |_| MissingNode(key)
			elapsed = match step.wait {
				Missing => "Unmeasured"
				Observed(ms) => ms.to_str()
			}
			marker = if (step.longest) "Longest wait" else ""
			$rows = $rows.append({ ..row, cells: row.cells.append(elapsed).append(marker) })
		}
		links = plan.rows.drop_first(steps.len()).map(|row| { ..row, cells: row.cells.concat(["", ""]) })
		summary = if delays.is_empty() {
			"No positive waits recorded."
		} else {
			"Longest observed wait at ${Str.join_with(delays.map(|step| step.vertex.label), ", ")}."
		}
		Ok({ ..plan, rows: $rows.concat(links), columns: plan.columns.concat(["Wait (ms)", "Delay"]), description: "${plan.description} ${summary}" })
	}

	## A container key names a team or subsystem. Cards reference their
	## innermost group by owner. Leave it blank to place a card at the root.
	ArchitectureProps := {
		title : Str,
		nodes : List(DiagramGraph.Vertex),
		edges : List(DiagramGraph.Edge),
		groups : List(DiagramGraph.Container),
		direction : DiagramLayout.Direction ?? LeftToRight,
		highlight : List(Str) ?? [],
		revision : U64 ?? 0,
	}

	## Draw subsystems as nested groups. An unknown parent or card owner returns `MissingOwner`.
	architecture : ArchitectureProps -> Try(Viz.Plan, Error)
	architecture = |props| {
		result = DiagramGraph.architecture({ nodes: props.nodes, edges: props.edges }, { groups: props.groups, direction: props.direction })?
		Ok(drawing(result, { title: props.title, highlight: props.highlight, revision: props.revision }))
	}

	## Use a fixed seed for reproducible force placement. A collapsed
	## owner replaces its members with one card and counts each node once.
	NetworkProps := {
		title : Str,
		nodes : List(DiagramGraph.Vertex),
		edges : List(DiagramGraph.Edge),
		collapsed : List(Str) ?? [],
		seed : U32 ?? 0,
		iterations : U64 ?? 64,
		highlight : List(Str) ?? [],
		revision : U64 ?? 0,
	}

	## Lay out the network after collapsing the requested owners. More than 2,048 nodes, 8,192 edges or 512 iterations returns `TooLarge`.
	network : NetworkProps -> Try(Viz.Plan, Error)
	network = |props| {
		input = { nodes: props.nodes, edges: props.edges }
		graph = if props.collapsed.is_empty() {
			input
		} else {
			DiagramGraph.collapse(input, props.collapsed)?
		}
		result = DiagramGraph.network(graph, { seed: props.seed, iterations: props.iterations })?
		Ok(drawing(result, { title: props.title, highlight: props.highlight, revision: props.revision }))
	}

	## Project an existing layout into a second view with no text or
	## edge labels. The viewport rectangle uses plan coordinates. Link
	## the selection to the main view to jump by the original card key.
	minimap : DiagramGraph.Drawing, { title : Str, visible : Viz.Rect } -> Viz.Plan
	minimap = |placed, props| {
		var $marks = []
		for link in placed.links {
			if link.points.len() > 1 {
				$marks = $marks.append(path_mark(link.points, { token: "@viz.axis", stroke: 1.0 }))
			}
		}
		for card in placed.cards {
			rect = card.rect
			$marks = $marks.append(
				Viz.Mark.{
					key: card.vertex.key,
					label: card.vertex.label,
					shape: Box({ x: rect.x.to_f32_wrap(), y: rect.y.to_f32_wrap(), w: rect.w.to_f32_wrap(), h: rect.h.to_f32_wrap() }),
				},
			)
		}
		{ x, y, w, h } = props.visible
		border = Viz.Mark.{ foreground: Bool.True, shape: Line([{ x, y }, { x: x + w, y }, { x: x + w, y: y + h }, { x, y: y + h }, { x, y }]), token: "@viz.negative", stroke: 2.0 }
		Viz.Plan.{ title: props.title, width: placed.width.to_f32_wrap(), height: placed.height.to_f32_wrap(), marks: $marks.append(border), columns: ["Owner"], rows: placed.cards.map(|c| Viz.Row.{ key: c.vertex.key, label: c.vertex.label, cells: [c.vertex.owner] }) }
	}

	## Replay accepted transitions to drive an event list or an inspector.
	Machine : DiagramState

	## List accepted transition keys in order, including repeats. An empty history starts at the initial state.
	TransitionProps := {
		title : Str,
		model : DiagramState.Model,
		history : List(Str) ?? [],
		direction : DiagramLayout.Direction ?? LeftToRight,
		revision : U64 ?? 0,
	}

	## Highlight the current state after replaying transition keys. Event
	## captions include guard descriptions. Unreachable states stay in the
	## diagram with a keyed diagnostic. Use Machine.replay to drive navigation.
	transitions : TransitionProps -> Try(Viz.Plan, Error)
	transitions = |props| {
		run = DiagramState.replay(props.model, props.history)?
		placed = DiagramGraph.directed(run.graph, props.direction)?
		plan = drawing(placed, { title: props.title, revision: props.revision, highlight: [run.current] })
		unreachable = run.unreachable.fold(Set.empty(), |keys, key| keys.insert(key))
		available = run.available.fold(Set.empty(), |keys, key| keys.insert(key))
		rows = plan.rows.map_with_index(
			|row, i| {
				status = if row.key == run.current {
					"Current"
				} else if unreachable.contains(row.key) {
					"Unreachable"
				} else if available.contains(row.key) {
					"Next transition"
				} else if i >= props.model.states.len() {
					"Transition"
				} else {
					"State"
				}
				{ ..row, cells: row.cells.append(status) }
			},
		)
		issues = run.unreachable.map(|key| Viz.Issue.{ key, code: "unreachable-state", message: "No sequence of transitions reaches this state from the initial state." })
		current = rows.find_first(|row| row.key == run.current).map_ok(|row| row.label) ?? run.current
		Ok({ ..plan, rows, columns: plan.columns.append("Status"), issues: plan.issues.concat(issues), description: "Current state ${current}. ${run.available.len().to_str()} possible transitions. Dashed arrows indicate return paths." })
	}

	## A named lifeline. Use its key as a message source or destination.
	Participant : { key : Str, label : Str }

	## Set `time` to show a timestamp in place of the event number. `Reply` draws a dashed arrow.
	Message := { key : Str, source : Str, target : Str, label : Str, time : Str ?? "", style : [Call, Reply] ?? Call }

	## List up to 512 participants in display order and up to 8,192 messages in chronological order.
	SequenceProps := { title : Str, participants : List(Participant), messages : List(Message), revision : U64 ?? 0 }

	## Lifelines follow participant order. Arrows preserve message direction
	## and calls back to the same participant have their own return loop.
	sequence : SequenceProps -> Try(Viz.Plan, Error)
	sequence = |props| {
		if props.participants.is_empty() or props.participants.len() > 512 or props.messages.len() > 8192 {
			return Err(TooLarge)
		}
		var $width = 122.F32
		var $rail = 40.F32
		for actor in props.participants {
			$width = $width.max(Viz.measure(actor.label, 13.0) + 36.0)
		}
		for msg in props.messages {
			$width = $width.max(Viz.measure(msg.label, 12.0) + 40.0)
			$rail = $rail.max(Viz.measure(msg.time, 11.0) + 24.0)
		}
		if $width > 8192 or $rail > 8192 {
			return Err(BadMetrics(props.title))
		}
		height = props.messages.len().to_f32() * 58.0 + 76.0
		var $marks = []
		var $keys = Set.empty()
		var $locations = Dict.empty()
		var $x = $rail + $width * 0.5
		for actor in props.participants {
			if actor.key.is_empty() {
				return Err(EmptyKey)
			}
			if $keys.contains(actor.key) {
				return Err(DuplicateKey(actor.key))
			}
			$keys = $keys.insert(actor.key)
			$locations = $locations.insert(actor.key, $x)
			x = $x
			$marks = $marks.append(Viz.Mark.{ shape: Line([{ x, y: 40.0 }, { x, y: height - 10.0 }]), token: "@viz.axis", dash: [4.0, 4.0] })
				.append(Viz.Mark.{ shape: Box({ x: x - $width * 0.5 + 4.0, y: 6.0, w: $width - 8.0, h: 34.0 }), token: "@viz.1*0.16" })
				.append(Viz.Mark.{ shape: Text({ x, y: 23.0, text: actor.label, size: 13.0 }), token: "@viz.label" })
			$x = $x + $width
		}
		var $rows = []
		var $right_edge = $x - $width * 0.5 + 10.0
		for msg in props.messages {
			if msg.key.is_empty() {
				return Err(EmptyKey)
			}
			if $keys.contains(msg.key) {
				return Err(DuplicateKey(msg.key))
			}
			$keys = $keys.insert(msg.key)
			left = $locations.get(msg.source) ? |_| MissingNode(msg.source)
			right = $locations.get(msg.target) ? |_| MissingNode(msg.target)
			y = $rows.len().to_f32() * 58.0 + 79.0
			stamp = if msg.time.is_empty() {
				($rows.len() + 1).to_str()
			} else {
				msg.time
			}
			x = left.to_f64()
			end = right.to_f64()
			h = y.to_f64()
			points = if left == right {
				[{ x, y: h }, { x: x + 34, y: h }, { x: x + 34, y: h + 20 }, { x, y: h + 20 }]
			} else {
				[{ x, y: h }, { x: end, y: h }]
			}
			token = if msg.style == Call {
				"@viz.1"
			} else {
				"@viz.2"
			}
			style = if msg.style == Call {
				"Call"
			} else {
				"Reply"
			}
			path = path_mark(points, { token, dash: if (msg.style == Call) [] else [5.0, 3.0] })
			caption_width = Viz.measure(msg.label, 12.0) + 8.0
			(box_x, text_x, text_anchor) = if left == right {
				(left + 6.0, left + 10.0, Left)
			} else {
				((left + right - caption_width) * 0.5, (left + right) * 0.5, Center)
			}
			$right_edge = $right_edge.max(box_x + caption_width + 10.0)
			$marks = $marks.append({ ..path, key: msg.key, label: "${stamp} ${msg.source} → ${msg.target} ${msg.label}" })
				.append(Viz.Mark.{ shape: Text({ x: 8.0, y: y - 4.0, anchor: Left, text: stamp, size: 11.0 }), token: "@viz.label" })
				.append(Viz.Mark.{ shape: Box({ x: box_x, y: y - 21.0, w: caption_width, h: 18.0 }), token: "@map.label.halo" })
				.append(Viz.Mark.{ shape: Text({ x: text_x, y: y - 12.0, anchor: text_anchor, text: msg.label }), token: "@viz.label" })
			$marks = arrow($marks, { points, token })
			$rows = $rows.append(Viz.Row.{ key: msg.key, label: msg.label, cells: [stamp, msg.source, msg.target, style] })
		}
		Ok(
			Viz.Plan.{ title: props.title, width: $right_edge, height, revision: props.revision, marks: $marks, description: "Ordered hand-offs. Replies use dashed arrows.", columns: ["When", "From", "To", "Message"], rows: $rows },
		)
	}

	## Use the elapsed calendar by default or supply a working calendar for the roadmap.
	GanttInput := { title : Str, tasks : List(Charts.GanttTask), dependencies : List(Charts.GanttDependency) ?? [], calendar : DiagramSchedule.Calendar ?? Elapsed }

	## Convert numeric task IDs to decimal keys and group numbers to owners. Timestamps stay in UTC milliseconds.
	from_gantt : GanttInput -> DiagramSchedule.Props
	from_gantt = |props| {
		tasks = props.tasks.map(
			|task| DiagramSchedule.Task.{
				key: task.id.to_str(),
				label: task.label,
				owner: "Group ${task.group.to_str()}",
				start_ms: task.start_ms,
				end_ms: task.end_ms,
				kind: if (task.milestone) Milestone else Task,
				progress: if (task.milestone) Unknown else Fraction(task.progress),
			},
		)
		dependencies = props.dependencies.map(
			|dep| {
				source = dep.from_id.to_str()
				target = dep.to_id.to_str()
				{ key: "${source}->${target}", source, target }
			},
		)
		DiagramSchedule.Props.{ title: props.title, tasks, dependencies, calendar: props.calendar }
	}

	## Project the same schedule onto a dependency graph. Use Graph.loops
	## and Graph.trace before placing it to inspect a blocking hand-off.
	dependency_graph : DiagramSchedule.Props -> DiagramGraph.Input
	dependency_graph = |props| {
		nodes = props.tasks.map(|task| DiagramGraph.Vertex.{ key: task.key, label: task.label, owner: task.owner, role: if (task.kind == Milestone) End else Step })
		edges = props.dependencies.map(|link| DiagramGraph.Edge.{ key: link.key, source: link.source, target: link.target })
		{ nodes, edges }
	}

	## Workday arithmetic and typed milestone or task inputs.
	Schedule : DiagramSchedule

	## Plot tasks and milestones in UTC, with optional weekend and holiday
	## compression. An early start produces a warning on its dependency.
	roadmap : DiagramSchedule.Props -> Try(Viz.Plan, Error)
	roadmap = DiagramSchedule.roadmap

	## Qualitative data for comparisons, ecosystems and exact set intersections.
	Strategy : DiagramStrategy

	## Show transitions between two named states, one row per change.
	changes : DiagramStrategy.Changes -> Try(Viz.Plan, Error)
	changes = DiagramStrategy.changes

	## Compare text columns. An incomplete row reports its business key.
	matrix : DiagramStrategy.Matrix -> Try(Viz.Plan, Error)
	matrix = DiagramStrategy.matrix

	## Compare capability coverage by team or product.
	capabilities : DiagramStrategy.Capabilities -> Try(Viz.Plan, Error)
	capabilities = DiagramStrategy.capabilities

	## Group names into ordered ecosystem columns.
	ecosystem : DiagramStrategy.Ecosystem -> Try(Viz.Plan, Error)
	ecosystem = DiagramStrategy.ecosystem

	## Two or three sets with exact membership counts and schematic circles.
	overlaps : DiagramStrategy.Ecosystem -> Try(Viz.Plan, Error)
	overlaps = DiagramStrategy.overlaps

}

PathStyle := { token : Str, stroke : F32 ?? 1.5, dash : List(F32) ?? [] }

path_mark : List(DiagramLayout.Point), PathStyle -> Viz.Mark
path_mark = |points, style| Viz.Mark.{
	shape: Line(points.map(|pt| Viz.Point.{ x: pt.x.to_f32_wrap(), y: pt.y.to_f32_wrap() })),
	token: style.token,
	stroke: style.stroke,
	dash: style.dash,
}

CardStyle : { key : Str, label : Str, description : Str, detail : Str, rect : DiagramLayout.Rect, token : Str, inset_left : F64 }

card_marks : List(Viz.Mark), CardStyle -> List(Viz.Mark)
card_marks = |marks, card| {
	rect = card.rect
	x = (rect.x + card.inset_left + 0.5 * (rect.w - card.inset_left)).to_f32_wrap()
	y = (rect.y + 0.5 * rect.h).to_f32_wrap()
	offset = if card.detail.is_empty() {
		0.F32
	} else {
		9.F32
	}
	labelled = marks.append(
		Viz.Mark.{
			key: card.key,
			label: card.description,
			shape: Box({ x: rect.x.to_f32_wrap(), y: rect.y.to_f32_wrap(), w: rect.w.to_f32_wrap(), h: rect.h.to_f32_wrap() }),
			token: card.token,
		},
	).append(Viz.Mark.{ shape: Text({ x, y: y - offset, text: card.label, size: 13.0 }), token: "@viz.label" })
	if card.detail.is_empty() {
		labelled
	} else {
		labelled.append(Viz.Mark.{ shape: Text({ x, y: y + 10.0, text: card.detail, size: 11.0 }), token: "@viz.label" })
	}
}

## Formatted values and subtraction signs survive folding.
expect {
	match Diagrams.tree({
		title: "Forecast",
		root: "profit",
		nodes: [
			{ key: "profit", label: "Profit", detail: "$10m" },
			{ key: "freight", label: "Freight", detail: "$7.5m", parent: Parent("profit"), relation: Subtract },
		],
	}) {
		Ok(plan) => plan.rows.map(|r| r.key) == ["profit", "freight"] and plan.rows.map(|r| r.cells) == [["", "", "$10m", "Expanded"], ["profit", "−", "$7.5m", "Leaf"]]
		Err(_) => Bool.False
	}
}

valid_axis : Diagrams.Axis -> Bool
valid_axis = |axis| axis.min.is_finite() and axis.max.is_finite() and (axis.max - axis.min).is_finite()
	and axis.max > axis.min and axis.threshold >= axis.min and axis.threshold <= axis.max

## Preserve the rounded F32 endpoints used when painting a score label.
obstacle : Viz.Rect -> DiagramLayout.Rect
obstacle = |rect| { x: rect.x.to_f64(), y: rect.y.to_f64(), w: (rect.x + rect.w).to_f64() - rect.x.to_f64(), h: (rect.y + rect.h).to_f64() - rect.y.to_f64() }

## A candidate exactly on the crossing belongs to the high-high quadrant.
expect {
	axis = { label: "Risk", min: 0.F64, max: 10.F64, threshold: 5.F64 }
	item = { key: "a", label: "A", x: 5.F64, y: 5.F64 }
	Diagrams.quadrant(item, { x_axis: axis, y_axis: axis }) == Ok(HighHigh)
		and Diagrams.quadrant({ ..item, x: 4.9 }, { x_axis: axis, y_axis: axis }) == Ok(LowHigh)
		and Diagrams.quadrant({ ..item, x: 10.1 }, { x_axis: axis, y_axis: axis }) == Err(OutOfRange("a"))
		and match Diagrams.quadrants({ title: "Review", x_axis: axis, y_axis: axis, items: [item, { ..item, key: "b" }] }) {
			Ok(plan) => plan.rows.len() == 2 and plan.issues.any(|issue| issue.code == "overlap")
			Err(_) => Bool.False
		}
}

arrow : List(Viz.Mark), { points : List(DiagramLayout.Point), token : Str } -> List(Viz.Mark)
arrow = |marks, { points, token }| {
	match points.last() {
		Err(_) => marks
		Ok(tip) => {
			var $end = points.len()
			while $end > 1 {
				$end = $end - 1
				prev = points.get($end - 1) ?? tip
				dx = tip.x - prev.x
				dy = tip.y - prev.y
				len = (dx * dx + dy * dy).sqrt()
				if len > 0.001 {
					x = dx / len * 7.0
					y = dy / len * 7.0
					return marks.append(
						path_mark(
							[
								{ x: tip.x - x + y * 0.5, y: tip.y - y - x * 0.5 },
								tip,
								{ x: tip.x - x - y * 0.5, y: tip.y - y + x * 0.5 },
							],
							{ token, stroke: 2.0 },
						),
					)
				}
			}
			marks
		}
	}
}

## Feedback links carry an explicit table role and a dashed line.
expect {
	match Diagrams.directed({
		title: "Handoff",
		nodes: [{ key: "a", label: "Intake" }, { key: "b", label: "Pick" }],
		edges: [{ key: "ab", source: "a", target: "b" }, { key: "ba", source: "b", target: "a", kind: Feedback }],
	}) {
		Ok(plan) => plan.rows.len() == 4 and plan.marks.any(|mark| mark.key == "ba" and !mark.dash.is_empty())
		Err(_) => Bool.False
	}
}

## A self-call consumes exactly one row, offsets its caption right of the lifeline and masks with an opaque halo.
expect {
	match Diagrams.sequence({ title: "Retry", participants: [{ key: "a", label: "A" }], messages: [{ key: "retry", source: "a", target: "a", label: "Recount six cartons" }] }) {
		Ok(plan) => {
			lifeline_x = plan.marks.find_first(
				|m| match m.shape {
					Line([top, _]) => top.y == 40.0
					_ => Bool.False
				},
			).map_ok(
				|m| match m.shape {
					Line([top, _]) => top.x
					_ => 0.0
				},
			) ?? 0.0
			has_halo = plan.marks.any(
				|m| match m.shape {
					Box(b) => m.token == "@map.label.halo" and b.x > lifeline_x and b.x + b.w <= plan.width
					_ => Bool.False
				},
			)
			has_text = plan.marks.any(
				|m| match m.shape {
					Text(t) => t.text == "Recount six cartons" and t.anchor == Left and t.x > lifeline_x
					_ => Bool.False
				},
			)
			plan.rows.len() == 1 and has_halo and has_text and plan.marks.any(
				|mark| match mark.shape {
					Line(points) => mark.key == "retry" and points.len() == 4
					_ => Bool.False
				},
			)
		}
		Err(_) => Bool.False
	}
}

## A highlighted decision card offsets its label past the top-left diamond badge.
expect {
	match Diagrams.directed({
		title: "Decision",
		nodes: [{ key: "stock", label: "Stock check", detail: "08:18 · held", role: Decision, metrics: Measured({ width: 78.0, height: 38.0 }) }],
		edges: [],
		highlight: ["stock"],
	}) {
		Ok(plan) => {
			box = plan.marks.find_first(
				|m| match m.shape {
					Box(_) => m.key == "stock"
					_ => Bool.False
				},
			)
			text = plan.marks.find_first(
				|m| match m.shape {
					Text(t) => t.text == "> Stock check"
					_ => Bool.False
				},
			)
			match (box, text) {
				(Ok(b), Ok(t)) => match (b.shape, t.shape) {
					(Box(r), Text(lbl)) => lbl.x > r.x + r.w * 0.5 and lbl.x - Viz.measure(lbl.text, lbl.size) * 0.5 > r.x + 16.0
					_ => Bool.False
				}
				_ => Bool.False
			}
		}
		Err(_) => Bool.False
	}
}

## One Gantt source can drive both a timeline and an impact trace.
expect {
	input = Diagrams.from_gantt({
		title: "Cutover",
		tasks: [
			{ id: 4, label: "Check", start_ms: 0, end_ms: 1000, progress: 0.25 },
			{ id: 7, label: "Ship", start_ms: 1000, end_ms: 1000, milestone: Bool.True },
		],
		dependencies: [{ from_id: 4, to_id: 7 }],
	})
	graph = Diagrams.dependency_graph(input)
	DiagramGraph.trace(graph, { key: "7", direction: Upstream }) == Ok(["7", "4"])
		and match Diagrams.roadmap(input) {
			Ok(plan) => plan.rows.map(|r| r.key) == ["4", "7", "4->7"] and plan.rows.first().map_ok(|row| row.cells.last()) == Ok(Ok("0.25"))
			Err(_) => Bool.False
		}
}

## Employee rows remain unique when the same manager receives a cross-link.
expect {
	match Diagrams.organisation({
		title: "Organisation",
		root: "hq",
		nodes: [
			{ key: "hq", label: "HQ" },
			{ key: "sales", label: "Sales", parent: Parent("hq") },
			{ key: "ops", label: "Ops", parent: Parent("hq") },
		],
		secondary: [{ key: "support", employee: "sales", manager: "ops", label: "Field" }],
	}) {
		Ok(plan) => plan.rows.count_if(|row| row.cells.first() == Ok("Employee")) == 3 and plan.rows.any(|row| row.cells.last() == Ok("Field"))
		Err(_) => Bool.False
	}
}

## The diagram and accessible rows agree on the result of an event trace.
expect {
	match Diagrams.transitions({
		title: "Fulfilment",
		model: {
			initial: "held",
			states: [{ key: "held", label: "Held" }, { key: "ready", label: "Ready" }, { key: "sent", label: "Sent", terminal: Bool.True }, { key: "unknown", label: "Unknown" }],
			transitions: [{ key: "retry", source: "held", target: "held", event: "Recount" }, { key: "release", source: "held", target: "ready", event: "Release", guard: "Count matches" }, { key: "dispatch", source: "ready", target: "sent", event: "Dispatch" }],
		},
		history: ["retry", "release"],
	}) {
		Ok(plan) => plan.description.contains("Ready") and plan.rows.len() == 7
			and plan.issues.any(|issue| issue.key == "unknown" and issue.code == "unreachable-state")
			and plan.rows.any(|row| row.key == "release" and row.cells.contains("Release [Count matches]"))
			and plan.rows.any(|row| row.key == "ready" and row.cells.last() == Ok("Current"))
			and plan.rows.any(|row| row.key == "dispatch" and row.cells.last() == Ok("Next transition"))
		Err(_) => Bool.False
	}
}

## Team order is stable across equal waits. The list keeps full labels
## and raw elapsed milliseconds, including waits below the maximum.
expect {
	match Diagrams.swimlanes({
		title: "Review",
		nodes: [{ key: "check", label: "Check", owner: "Ops" }, { key: "approve", label: "Approve", owner: "Credit" }, { key: "send", label: "Send", owner: "Ops" }],
		edges: [{ key: "submit", source: "check", target: "approve" }, { key: "release", source: "approve", target: "send" }],
		waits: [{ key: "check", ms: 40 }, { key: "approve", ms: 40 }, { key: "send", ms: 5 }],
	}) {
		Ok(plan) => plan.rows.map(|r| r.key) == ["check", "send", "approve", "submit", "release"] and plan.rows.count_if(|r| r.cells.last() == Ok("Longest wait")) == 2
			and plan.rows.all(|r| r.cells.len() == plan.columns.len()) and plan.description.contains("Check, Approve")
		Err(_) => Bool.False
	}
}
