app [target] {
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
	viz: "../../../build/star/platform/test.roc",
}

import viz.Diagrams
import viz.DiagramGraph as Graph
import viz.DiagramLayout as Layout
import viz.Viz
import star.Fuzz

## Every business key shown on a mark has an accessible row. The table
## may have extra keys when a route or a label could not be drawn.
check_plan : Viz.Plan, List(Str) -> {}
check_plan = |plan, keys| {
	if plan.width <= 0 or plan.height <= 0 or !plan.width.is_finite() or !plan.height.is_finite() {
		crash "Invalid plan dimensions"
	}
	if plan.rows.map(|row| row.key) != keys {
		crash "Reading order changed or a key was lost"
	}
	if plan.rows.any(|row| row.cells.len() != plan.columns.len()) {
		crash "Incomplete accessible table"
	}
	for mark in plan.marks {
		if !mark.key.is_empty() and !keys.contains(mark.key) {
			crash "Mark missing from table"
		}
		is_finite = match mark.shape {
			Text(t) => t.x.is_finite() and t.y.is_finite() and t.size > 0
			Box(b) => b.x.is_finite() and b.y.is_finite() and b.w.is_finite() and b.h.is_finite() and b.w > 0 and b.h > 0
			Dot(d) => d.x.is_finite() and d.y.is_finite() and d.r.is_finite() and d.r > 0
			Line(points) | Polygon(points) => points.len() >= 2 and points.all(|p| p.x.is_finite() and p.y.is_finite())
		}
		if !is_finite {
			crash "Invalid geometry"
		}
	}
}

## Four vertices suffice for branching paths, disjoint cycles and self-loops.
## Warshall's transitive closure provides an independent oracle for traces
## and strongly connected components. Reachability here requires one edge.
check_graph : List(U8) -> Try({}, Diagrams.Error)
check_graph = |bytes| {
	keys = ["a", "b", "c", "d"]
	var $paths = Set.empty()
	var $edges = []
	for (choice, i) in bytes.take_first(16).map_with_index(|value, index| (value, index)) {
		if choice % 2 == 1 {
			source = keys.get(i // 4) ?? crash "Row outside 4x4 graph"
			target_key = keys.get(i % 4) ?? crash "Column outside 4x4 graph"
			$paths = $paths.insert((source, target_key))
			$edges = $edges.append(Graph.Edge.{ key: i.to_str(), source, target: target_key })
		}
	}
	graph = { nodes: keys.map(|key| Graph.Vertex.{ key, label: "Site" }), edges: $edges }
	for mid in keys {
		for from in keys {
			for to in keys {
				if $paths.contains((from, mid)) and $paths.contains((mid, to)) {
					$paths = $paths.insert((from, to))
				}
			}
		}
	}
	paths = $paths
	components = Graph.loops(graph)?
	for key in keys {
		down = Graph.trace(graph, { key, direction: Downstream })?
		up = Graph.trace(graph, { key, direction: Upstream })?
		forward = keys.keep_if(|k| k == key or paths.contains((key, k)))
		back = keys.keep_if(|k| k == key or paths.contains((k, key)))
		if down.len() != forward.len() or !forward.all(|k| down.contains(k)) {
			crash "Incorrect downstream reachability"
		}
		if up.len() != back.len() or !back.all(|k| up.contains(k)) {
			crash "Incorrect upstream reachability"
		}
		expected = keys.keep_if(|k| paths.contains((key, k)) and paths.contains((k, key)))
		group = components.join_map(|part| if (part.contains(key)) part else [])
		if group.len() != expected.len() or !expected.all(|k| group.contains(k)) {
			crash "Incorrect cycle membership"
		}
	}
	match Graph.cycle(graph)? {
		Acyclic => if keys.any(|k| paths.contains((k, k))) {
			crash "Cycle missing"
		}
		Cycle(walk) => {
			if walk.len() < 2 or walk.first() != walk.last() {
				crash "Open cycle"
			}
			var $previous = walk.first() ?? crash "Empty walk"
			for next in walk.drop_first(1) {
				from = $previous
				if !graph.edges.any(|e| e.source == from and e.target == next) {
					crash "Cycle used a nonexistent edge"
				}
				$previous = next
			}
		}
	}
	Ok({})
}

is_contained : Layout.Rect, Layout.Rect -> Bool
is_contained = |child, parent| child.x >= parent.x and child.y >= parent.y and child.x + child.w <= parent.x + parent.w and child.y + child.h <= parent.y + parent.h

## The router may move a blocked edge to the table, but must report it.
## Check the concrete line segments against unrelated card interiors.
check_routes : Graph.Drawing -> {}
check_routes = |drawing| {
	bounds = { x: 0.F64, y: 0.F64, w: drawing.width, h: drawing.height }
	for card in drawing.cards {
		if !is_contained(card.rect, bounds) {
			crash "Card outside layout bounds"
		}
		if !drawing.groups.is_empty() {
			owner = drawing.groups.find_first(|g| g.key == card.vertex.owner) ?? crash "Missing team"
			if !is_contained(card.rect, owner.rect) {
				crash "Card outside team"
			}
		}
	}
	for link in drawing.links {
		if link.points.is_empty() and !drawing.warnings.contains(Reroute(link.edge.key)) {
			crash "Route lost without a diagnostic"
		}
		var $last = link.points.first()
		for finish in link.points.drop_first(1) {
			start = $last ?? crash "Missing route start"
			if (start.x - finish.x).abs() > 0.000001 and (start.y - finish.y).abs() > 0.000001 {
				crash "Non-orthogonal link ${Str.inspect((link.edge.key, drawing.groups.len(), start, finish))}"
			}
			for card in drawing.cards {
				key = card.vertex.key
				r = card.rect
				if key != link.edge.source and key != link.edge.target {
					crosses_x = start.x.min(finish.x) < r.x + r.w and start.x.max(finish.x) > r.x
					crosses_y = start.y.min(finish.y) < r.y + r.h and start.y.max(finish.y) > r.y
					if crosses_x and crosses_y {
						crash "Link crosses an unrelated card"
					}
				}
			}
			$last = Ok(finish)
		}
	}
}

## One approval leaves Sales, visits two operations and returns to Sales.
## Both operations have the same label. Only the keys distinguish them.
order : U8 -> Graph.Input
order = |seed| {
	nodes: [
		Graph.Vertex.{ key: "a", label: "Submit", owner: "sales" },
		{ key: "b", label: "Check", owner: "ops", role: Decision, metrics: Measured({ width: 74 + seed.to_f64(), height: 25 }) },
		{ key: "c", label: "Check", owner: "ops" },
		{ key: "d", label: "Confirm", owner: "sales" },
	],
	edges: [
		Graph.Edge.{ key: "ab", source: "a", target: "b", output_label: "Order", input_label: "Queue" },
		{ key: "bc", source: "b", target: "c", label: "Accept" },
		{ key: "cd", source: "c", target: "d" },
		{ key: "cb", source: "c", target: "b", kind: Feedback, label: "Retry" },
	],
}

order_keys = ["a", "b", "c", "d", "ab", "bc", "cd", "cb"]

check_architecture : U8 -> Try({}, Diagrams.Error)
check_architecture = |seed| {
	graph = order(seed)
	direction = if (seed % 2 == 0) TopDown else LeftToRight
	groups = [Graph.Container.{ key: "ops", label: "Warehouse", parent: Parent("division") }, { key: "sales", label: "Sales" }, { key: "division", label: "Fulfilment" }]
	drawing = Graph.architecture(graph, { groups, direction })?
	check_routes(drawing)
	outer = drawing.groups.find_first(|g| g.key == "division") ?? crash "Missing division"
	inner = drawing.groups.find_first(|g| g.key == "ops") ?? crash "Missing nested group"
	if !is_contained(inner.rect, outer.rect) {
		crash "Group outside division"
	}
	plan = Diagrams.architecture({ title: "Fulfilment", nodes: graph.nodes, edges: graph.edges, groups, direction })?
	check_plan(plan, order_keys)
	if !plan.rows.any(|row| row.key == "cb" and row.cells.first() == Ok("Feedback")) {
		crash "Retry was reversed"
	}
	directed = Graph.directed(graph, direction)?
	check_routes(directed)
	check_plan(Diagrams.drawing(directed, { title: "Flow", highlight: ["c"] }), order_keys)
	contracted = Graph.collapse(graph, ["ops"])?
	if contracted.edges.map(|e| (e.key, e.source, e.target)) != [("ab", "a", "ops"), ("cd", "ops", "d")] {
		crash "Contraction changed the external hand-offs"
	}
	Ok({})
}

check_queues : List(U8) -> Try({}, Diagrams.Error)
check_queues = |bytes| {
	graph = order(bytes.first() ?? 0)
	waits = bytes.take_first(4).map_with_index(|b, i| { ms: b.to_u64(), key: order_keys.get(i) ?? crash "Missing step" })
	plan = Diagrams.swimlanes({ title: "Queue", nodes: graph.nodes, edges: graph.edges, waits })?
	check_plan(plan, if (waits.is_empty()) order_keys else ["a", "d", "b", "c", "ab", "bc", "cd", "cb"])
	for wait in waits {
		longest = wait.ms > 0 and waits.all(|other| other.ms <= wait.ms)
		row = plan.rows.find_first(|r| r.key == wait.key) ?? crash "Missing wait"
		if (row.cells.last() == Ok("Longest wait")) != longest {
			crash "Tied or zero wait misclassified"
		}
	}
	messages = graph.edges.map(|e| Diagrams.Message.{ key: e.key, label: "Send", source: e.source, target: e.target, style: if (e.kind == Feedback) Reply else Call })
	events = Diagrams.sequence({ title: "Sequence", participants: graph.nodes.map(|v| { key: v.key, label: v.label }), messages })?
	check_plan(events, ["ab", "bc", "cd", "cb"])
	if events.rows.map(|r| r.cells.last()) != [Ok("Call"), Ok("Call"), Ok("Call"), Ok("Reply")] {
		crash "Sequence order changed"
	}
	Ok({})
}

## Visit whole hours within a three-week window. Day zero is Thursday,
## so positive and negative dates use the same weekday lookup.
hour = 3600000.I64

check_calendar : List(U8) -> Try({}, Diagrams.Error)
check_calendar = |bytes| {
	first = (bytes.first() ?? 0).to_i64() - 128
	length = (bytes.get(1) ?? 0).to_i64() + 1
	holiday = (bytes.last() ?? 0).to_i64() - 128
	holiday_day = (holiday + 168) // 24
	calendar = Workdays({ closed_days: [holiday * hour, holiday * hour, holiday * hour + 1] })
	var $count = 0.I64
	var $h = first
	while $h < first + length {
		day = ($h + 168) // 24
		if day % 7 != 2 and day % 7 != 3 and day != holiday_day {
			$count = $count + 1
		}
		$h = $h + 1
	}
	start_ms = first * hour
	end_ms = (first + length) * hour
	duration = Diagrams.Schedule.duration_ms({ start_ms, end_ms, calendar })?
	if duration != $count * hour {
		crash "Calendar duration diverged from hourly enumeration"
	}
	cut = end_ms - (length % 2) * hour
	plan = Diagrams.roadmap({
		title: "Shipping",
		calendar,
		tasks: [
			{ key: "pack", label: "Prepare", owner: "Store", start_ms, end_ms },
			{ key: "load", label: "Collect", owner: "Carrier", kind: Milestone, start_ms: cut, end_ms: cut },
		],
		dependencies: [{ key: "release", source: "pack", target: "load" }],
	})?
	check_plan(plan, ["pack", "load", "release"])
	if plan.issues.any(|err| err.code == "early-start" and err.key == "release") != (cut < end_ms) {
		crash "Missed a hand-off violation"
	}
	if plan.issues.any(|err| err.code == "closed-span" and err.key == "pack") != (duration == 0) {
		crash "Hidden duration warning mismatch"
	}
	Ok({})
}

## Generate a legal stream from the parity of the number of toggles.
## Repeated retries keep their identity in the history.
machine : Diagrams.Machine.Model
machine = {
	initial: "open",
	states: [{ key: "open", label: "Open" }, { key: "hold", label: "On hold" }, { key: "final", label: "Done", terminal: Bool.True }, { key: "external", label: "Imported" }],
	transitions: [
		{ key: "pause", source: "open", target: "hold", event: "Pause" },
		{ key: "finish", source: "open", target: "final", event: "Done" },
		{ key: "resume", source: "hold", target: "open", event: "Release", guard: "Counted", feedback: Bool.True },
		{ key: "retry", source: "hold", target: "hold", event: "Retry" },
	],
}

check_history : List(U8) -> Try({}, Diagrams.Error)
check_history = |bytes| {
	var $history = []
	var $expected = ["open"]
	var $paused = Bool.False
	for b in bytes {
		if $paused and b % 2 == 0 {
			$history = $history.append("retry")
		} else {
			$history = $history.append(if ($paused) "resume" else "pause")
			$paused = !$paused
		}
		$expected = $expected.append(if ($paused) "hold" else "open")
	}
	current = if ($paused) "hold" else "open"
	next = if ($paused) ["resume", "retry"] else ["pause", "finish"]
	history = $history
	run = Diagrams.Machine.replay(machine, history)?
	if run.visited != $expected or run.current != current or run.available != next {
		crash "State replay diverged from the toggle model"
	}
	bad = if ($paused) "pause" else "retry"
	if Diagrams.Machine.replay(machine, history.append(bad)) != Err(InvalidTransition({ key: bad, current })) {
		crash "Invalid event accepted"
	}
	plan = Diagrams.transitions({ title: "Events", model: machine, history })?
	check_plan(plan, ["open", "hold", "final", "external", "pause", "finish", "resume", "retry"])
	keys_for = |status| plan.rows.keep_if(|row| row.cells.last() == Ok(status)).map(|r| r.key)
	if keys_for("Current") != [current] or keys_for("Next transition") != next or keys_for("Unreachable") != ["external"] {
		crash "Transition table lost state"
	}
	Ok({})
}

## Fold either branch of a hierarchy with repeated labels. Compare against
## the visible business keys, independent of coordinates or paint order.
check_tree : List(U8) -> Try({}, Diagrams.Error)
check_tree = |bytes| {
	var $nodes = [Layout.Node.{ key: "root", label: "Group" }, { key: "east", label: "Branch", parent: Parent("root") }, { key: "west", label: "Branch", parent: Parent("root") }]
	var $east = []
	var $west = []
	for (b, i) in bytes.take_first(10).map_with_index(|b, i| (b, i)) {
		key = i.to_str()
		team = if b % 2 == 0 {
			$east = $east.append(key)
			"east"
		} else {
			$west = $west.append(key)
			"west"
		}
		$nodes = $nodes.append({ key, label: "Cost", parent: Parent(team), detail: b.to_str(), relation: Subtract })
	}
	nodes = $nodes
	hide_east = (bytes.first() ?? 0) < 128
	collapsed = if (hide_east) ["east"] else ["west"]
	visible = if (hide_east) ["root", "east", "west"].concat($west) else ["root", "east"].concat($east).append("west")
	direction = if (hide_east) TopDown else LeftToRight
	props = Diagrams.TreeProps.{ title: "Finance", nodes, root: "root", collapsed, direction }
	plan = Diagrams.tree(props)?
	check_plan(plan, visible)
	if plan.marks.keep_if(|mark| !mark.key.is_empty()).map(|mark| mark.key) != visible {
		crash "Tree mark order disagrees with outline"
	}
	org = Diagrams.organisation({ title: "Sales", nodes, root: "root", collapsed, direction, secondary: [{ key: "matrix", employee: "east", manager: "west", label: "Review" }] })?
	employees = org.rows.keep_if(|r| r.cells.first() == Ok("Employee")).map(|r| r.key)
	if employees != visible or org.rows.count_if(|r| r.key == "matrix") != 1 {
		crash "Secondary reporting changed headcount"
	}
	Ok({})
}

## Enumerate seven exact intersections. The visible counts include empty
## regions, while the table lists exactly one row for each member.
check_strategy : List(U8) -> Try({}, Diagrams.Error)
check_strategy = |bytes| {
	members = bytes.map_with_index(|byte, i| { key: i.to_str(), code: byte % 7 })
	names = [["A"], ["B"], ["A", "B"], ["C"], ["A", "C"], ["B", "C"], ["A", "B", "C"]]
	groups = |member| names.get(member.code.to_u64()) ?? crash "Unknown region"
	segments = ["A", "B", "C"].map(|name| { key: name, label: name, members: members.keep_if(|m| groups(m).contains(name)).map(|m| { key: m.key, label: "Platform" }) })
	plan = Diagrams.overlaps({ title: "Business units", segments })?
	if plan.rows.len() != members.len() {
		crash "Overlaps counted a platform twice"
	}
	for member in members {
		row = plan.rows.find_first(|r| r.key == member.key) ?? crash "Missing member"
		if row.cells != [Str.join_with(groups(member), ", ")] {
			crash "Membership changed"
		}
	}
	numbers = plan.marks.keep_oks(
		|mark| match mark.shape {
			Text(t) if t.size == 14 => Ok(t.text)
			_ => Err(Skip)
		},
	)
	counts = names.map_with_index(|_, i| members.count_if(|m| m.code.to_u64() == i).to_str())
	if counts != numbers {
		crash "Displayed intersection counts disagree"
	}
	ratings = members.map(|m| { key: m.key, label: "Platform", ratings: [if (m.code % 2 == 0) Unknown else Gap, Available] })
	matrix = Diagrams.capabilities({ title: "Support", columns: ["Local", "Global"], rows: ratings })?
	check_plan(matrix, members.map(|m| m.key))
	cells = members.map(|m| [if (m.code % 2 == 0) "Unknown" else "Gap", "Available"])
	if matrix.rows.map(|r| r.cells) != cells {
		crash "Missing evidence classified as a gap"
	}
	transitions = members.map(|m| { key: m.key, label: "Branch", before: "Local", after: if (m.code % 2 == 0) "Shared" else "Local" })
	changes = Diagrams.changes({ title: "Consolidation", rows: transitions })?
	offers = Diagrams.matrix({ title: "Service", columns: ["Previous", "Next"], rows: transitions.map(|item| { key: item.key, label: item.label, cells: [item.before, item.after] }) })?
	for result in [changes, offers] {
		check_plan(result, members.map(|m| m.key))
		if result.rows.map(|r| r.cells) != transitions.map(|item| [item.before, item.after]) {
			crash "Transition lost its before and after values"
		}
	}
	owners = ["A", "B", "C"].map(
		|name| {
			key: name,
			label: name,
			members: members.keep_if(|m| groups(m).first() == Ok(name)).map(|member| { key: member.key, label: "Branch" }),
		},
	)
	directory = Diagrams.ecosystem({ title: "Ownership", segments: owners })?
	expected = owners.join_map(|owner| owner.members.map(|m| (m.key, [owner.label])))
	if directory.rows.map(|row| (row.key, row.cells)) != expected {
		crash "Directory changed a member's primary owner"
	}
	Ok({})
}

## Rank ties count as high. Compare dot positions to the threshold for
## both axes and check coincident points retain independent identities.
check_quadrants : List(U8) -> Try({}, Diagrams.Error)
check_quadrants = |bytes| {
	x = bytes.first() ?? 128
	y = bytes.last() ?? 128
	item = { key: "now", label: "Local", x: x.to_f64(), y: y.to_f64() }
	axis = { min: 0.F64, max: 255.F64, threshold: 128.F64, label: "Score" }
	items = [{ ..item, key: "cut", x: 128, y: 128 }, item, { ..item, key: "other" }]
	plan = Diagrams.quadrants({ title: "Priority", x_axis: axis, y_axis: axis, items })?
	check_plan(plan, ["cut", "now", "other"])
	grade = |v| if (v >= 128) "High" else "Low"
	if plan.rows.map(|r| r.cells.last()) != [Ok("High / High"), Ok("${grade(x)} / ${grade(y)}"), Ok("${grade(x)} / ${grade(y)}")] {
		crash "Threshold equality changed"
	}
	if !plan.issues.any(|issue| issue.key == "other" and issue.code == "overlap") {
		crash "Coincident dots hidden"
	}
	dots = plan.marks.keep_oks(
		|mark| match mark.shape {
			Dot(d) => Ok(d)
			_ => Err(Skip)
		},
	)
	match dots {
		[cut, first, second] => {
			if (first.x < cut.x) != (x < 128) or (first.y > cut.y) != (y < 128) or first != second {
				crash "Axis direction changed"
			}
		}
		_ => crash "Lost a candidate"
	}
	Ok({})
}

## Validate typed diagnostics while varying the affected business key.
check_invalid : U8 -> Try({}, Diagrams.Error)
check_invalid = |seed| {
	key = seed.to_str()
	graph = order(seed)
	edge = Graph.Edge.{ key, source: "a", target: "b", input: Fixed({ side: Left, offset: 1.5 + seed.to_f64() }) }
	if Graph.directed({ ..graph, edges: [edge] }, TopDown) != Err(InvalidPort(key)) {
		crash "Bad port accepted"
	}
	if Graph.network(graph, { iterations: 513 }) != Err(TooLarge) {
		crash "Iteration cap ignored"
	}
	groups = [Graph.Container.{ key: "ops", label: "Region", parent: Parent("sales") }, { key: "sales", label: "Sales", parent: Parent("ops") }]
	if Graph.architecture(graph, { groups, direction: TopDown }) != Err(Cycle(["ops", "sales", "ops"])) {
		crash "Ownership cycle accepted"
	}
	task = Diagrams.Schedule.Task.{ key, label: "Task", start_ms: 0, end_ms: 1 }
	if Diagrams.roadmap({ title: "Cycle", tasks: [task, { ..task, key: "b" }], dependencies: [{ key: "go", source: key, target: "b" }, { key: "back", source: "b", target: key }] }) != Err(DependencyLoop([key, "b", key])) {
		crash "Circular dependency accepted"
	}
	if Diagrams.roadmap({ title: "Range", tasks: [{ ..task, end_ms: -1 }] }) != Err(InvalidInterval(key)) {
		crash "Negative duration accepted"
	}
	if Diagrams.matrix({ title: "Reading", columns: ["A", "B"], rows: [{ key, label: "Service", cells: ["Good"] }] }) != Err(RowWidth(key)) {
		crash "Incomplete row accepted"
	}
	Ok({})
}

check_case : List(U8) -> Try({}, Diagrams.Error)
check_case = |input| {
	bytes = input.drop_first(1)
	match (input.first() ?? 0) % 9 {
		0 => check_graph(bytes)
		1 => check_architecture(bytes.first() ?? 0)
		2 => check_queues(bytes)
		3 => check_calendar(bytes)
		4 => check_history(bytes)
		5 => check_tree(bytes)
		6 => check_strategy(bytes)
		7 => check_quadrants(bytes)
		_ => check_invalid(bytes.first() ?? 0)
	}
}

target = Fuzz.target_with({
	name: "diagram-planners",
	generator: Fuzz.list(Fuzz.u8, 17),
	test: |input| match check_case(input) {
		Ok({}) => Fuzz.keep
		Err(error) => crash Str.inspect((input, error))
	},
	show: Str.inspect,
	examples: [Fuzz.example({ name: "dense", revision: "1", make: || [0].concat(List.repeat(1, 16)) }), Fuzz.example({ name: "architecture", revision: "1", make: || [1, 255] }), Fuzz.example({ name: "queue-tie", revision: "1", make: || [2, 4, 8, 8] }), Fuzz.example({ name: "weekend", revision: "1", make: || [3, 167, 15, 165] }), Fuzz.example({ name: "retry", revision: "1", make: || [4, 13, 2, 2, 1] }), Fuzz.example({ name: "fold", revision: "1", make: || [5, 190, 201, 233, 6] }), Fuzz.example({ name: "sets", revision: "1", make: || [6, 0, 1, 2, 3, 4, 5, 6, 6] }), Fuzz.example({ name: "threshold", revision: "1", make: || [7, 128, 128] }), Fuzz.example({ name: "invalid", revision: "1", make: || [8, 65] })],
})

## Dense connectivity joins all vertices, including the self-loops.
expect check_graph(List.repeat(1, 16))? == {}

## Fold the team containing both checks without losing external hand-offs.
expect check_architecture(0)? == {} and check_architecture(255)? == {}

## Equal observations tie. A missing item has no measured wait.
expect check_queues([8, 4, 8])? == {} and check_queues([])? == {}

## Pre-epoch weekends and duplicate holiday closures are counted once.
expect check_calendar([5, 201, 10])? == {} and check_calendar([167, 15, 165])? == {}

## Repeated retries appear in the trace. The same action fails in the other state.
expect check_history([13, 2, 2, 1, 42])? == {} and check_history([])? == {}

## Collapsing either division retains both department heads and one reporting link.
expect check_tree([1, 2, 3, 4])? == {} and check_tree([190, 201, 233, 6])? == {}

## Check all seven regions, including repeated and absent memberships.
expect check_strategy([0, 1, 2, 3, 4, 5, 6, 6])? == {} and check_strategy([])? == {}

## Coincident, boundary and opposite-corner scores stay selectable.
expect check_quadrants([128, 128])? == {} and check_quadrants([0, 255])? == {}

## Invalid diagrams identify the affected entity or a closed walk.
expect check_invalid(0)? == {} and check_invalid(255)? == {}

## Each family is also exercised by ordinary roc test without a fuzz runner.
expect {
	for family in (0.U64).until(9) {
		for seed in (0.U64).until(48) {
			input = [family.to_u8_wrap()].concat(List.repeat(0.U64, seed % 17).map_with_index(|_, i| ((seed * 113 + i * 31) % 256).to_u8_wrap()))
			match check_case(input) {
				Ok({}) => {}
				Err(problem) => crash Str.inspect((input, problem))
			}
		}
	}
	Bool.True
}
