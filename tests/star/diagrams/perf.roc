app [target] {
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
	viz: "../../../build/star/platform/test.roc",
}

import viz.Diagrams
import viz.DiagramGraph as Graph
import viz.DiagramLayout as Layout
import viz.Viz

import viz.DiagramStrategy as Strategy
import star.Bench
import star.Star

cards : List(U64)
cards = [32, 64, 128, 256, 512]

handoffs : List(U64)
handoffs = [4, 8, 16, 32, 64]

## Measure full plans. Refusing an input must fail the benchmark.
plan : Try(Viz.Plan, Diagrams.Error) -> Viz.Plan
plan = |result| match result {
	Ok(value) => value
	Err(problem) => crash Str.inspect(problem)
}

division : U64 -> Diagrams.TreeProps
division = |n| {
	title: "Cost drivers",
	root: "0",
	nodes: List.repeat("", n).map_with_index(
		|_, i| Layout.Node.{
			key: i.to_str(),
			label: "Labour",
			detail: "$16,250",
			relation: Add,
			parent: if (i == 0) Root else Parent(((i - 1) // 4).to_str()),
		},
	),
}

chain : U64 -> Graph.Input
chain = |n| {
	nodes: List.repeat("", n).map_with_index(|_, i| Graph.Vertex.{ key: i.to_str(), label: "Review", owner: if (i < n // 2) "office" else "store" }),
	edges: List.repeat("", n - 1).map_with_index(|_, i| Graph.Edge.{ key: "e${i.to_str()}", source: i.to_str(), target: (i + 1).to_str() }),
}

directed : Graph.Input -> Viz.Plan
directed = |graph| plan(Diagrams.directed({ title: "Handoffs", nodes: graph.nodes, edges: graph.edges, direction: LeftToRight }))

architecture : Graph.Input -> Viz.Plan
architecture = |graph| plan(
	Diagrams.architecture({
		title: "Stores",
		nodes: graph.nodes,
		edges: graph.edges,
		direction: TopDown,
		groups: [{ key: "office", label: "Head office" }, { key: "store", label: "Local store", parent: Parent("field") }, { key: "field", label: "Operations" }],
	}),
)

shipping : U64 -> Diagrams.Schedule.Props
shipping = |n| {
	title: "Releases",
	calendar: Workdays({ closed_days: List.repeat(0.I64, n // 8).map_with_index(|_, i| i.to_i64_wrap() * 8 * 86400000) }),
	tasks: List.repeat("", n).map_with_index(
		|_, i| Diagrams.Schedule.Task.{ key: i.to_str(), label: "Ship", owner: "Warehouse", start_ms: i.to_i64_wrap() * 86400000, end_ms: (i + 1).to_i64_wrap() * 86400000 },
	),
	dependencies: chain(n).edges.map(|e| { key: e.key, source: e.source, target: e.target }),
}

handover : U64 -> Diagrams.SequenceProps
handover = |n| {
	title: "Handover",
	participants: [{ key: "sales", label: "Sales" }, { key: "ops", label: "Operations" }],
	messages: List.repeat("", n).map_with_index(
		|_, i| if (i % 2 == 0)
			Diagrams.Message.{ key: i.to_str(), label: "Request", source: "sales", target: "ops" }
		else Diagrams.Message.{ key: i.to_str(), label: "Response", source: "ops", target: "sales", style: Reply },
	),
}

regions : U64 -> Strategy.Capabilities
regions = |n| {
	title: "Coverage",
	columns: ["East", "West", "North", "South"],
	rows: List.repeat("", n).map_with_index(|_, i| { key: i.to_str(), label: "Service", ratings: [Available, Gap, Unknown, Partial] }),
}

scores : U64 -> Diagrams.QuadrantProps
scores = |n| {
	rows = (n // 32).max(16)
	{
		title: "Priority",
		width: 1100,
		height: 100 + 40 * rows.to_f32(),
		x_axis: { label: "Value", min: 0, max: 32, threshold: 16 },
		y_axis: { label: "Effort", min: 0, max: rows.to_f64(), threshold: 8 },
		items: List.repeat("", n).map_with_index(|_, i| { key: i.to_str(), label: "Site", x: (i % 32).to_f64(), y: (i // 32).to_f64() }),
	}
}

workflow : U64 -> Diagrams.Machine.Model
workflow = |n| {
	initial: "0",
	states: List.repeat("", n).map_with_index(|_, i| Diagrams.Machine.State.{ key: i.to_str(), label: "Pending" }),
	transitions: chain(n).edges.map(|e| Diagrams.Machine.Transition.{ key: e.key, source: e.source, target: e.target, event: "Approve" }),
}

replay : Diagrams.Machine.Model -> Diagrams.Machine.Replay
replay = |model| match Diagrams.Machine.replay(model, model.transitions.map(|t| t.key)) {
	Ok(run) => run
	Err(problem) => crash Str.inspect(problem)
}

migration : U64 -> Strategy.Changes
migration = |n| {
	title: "Migration",
	rows: List.repeat({}, n).map_with_index(|_, i| { key: i.to_str(), label: "Intake", before: "Manual", after: "Automated" }),
}

suppliers : U64 -> Strategy.Ecosystem
suppliers = |n| {
	members = List.repeat({}, n).map_with_index(|_, i| { key: i.to_str(), label: "Supplier" })
	{
		title: "Suppliers",
		segments: [
			{ key: "maker", label: "Maker", members: members.take_first(n // 2) },
			{ key: "retail", label: "Retail", members: members.drop_first(n // 2) },
		],
	}
}

compare : U64 -> Strategy.Matrix
compare = |n| {
	title: "Offers",
	columns: ["Assisted", "Self-service"],
	rows: List.repeat({}, n).map_with_index(|_, i| { key: i.to_str(), label: "Branch", cells: ["Phone", "Web"] }),
}

lanes : Graph.Input -> Viz.Plan
lanes = |graph| plan(Diagrams.swimlanes({ title: "Fulfilment", nodes: graph.nodes, edges: graph.edges }))

target = Star.suite([
	Bench.workload({ name: "Ownership lanes", cases: handoffs, setup: chain, run: lanes, max_growth: Linear }),
	Bench.workload({ name: "Migration changes", cases: cards, setup: migration, run: |p| plan(Diagrams.changes(p)), max_growth: Linear }),
	Bench.workload({ name: "Supplier ecosystem", cases: cards, setup: suppliers, run: |p| plan(Diagrams.ecosystem(p)), max_growth: Linear }),
	Bench.workload({ name: "Membership regions", cases: cards, setup: suppliers, run: |p| plan(Diagrams.overlaps(p)), max_growth: Linear }),
	Bench.workload({ name: "Offer matrix", cases: cards, setup: compare, run: |p| plan(Diagrams.matrix(p)), max_growth: Linear }),
	Bench.workload({ name: "Driver cards and connectors", cases: cards, setup: division, run: |p| plan(Diagrams.tree(p)), max_growth: Linear }),
	Bench.workload({ name: "Directed handoffs", cases: handoffs, setup: chain, run: directed, max_growth: Linear }),
	Bench.workload({ name: "Nested operations", cases: handoffs, setup: chain, run: architecture, max_growth: Linear }),
	Bench.workload({ name: "Workdays and dependencies", cases: handoffs, setup: shipping, run: |p| plan(Diagrams.roadmap(p)), max_growth: Linear }),
	Bench.workload({ name: "Alternating messages", cases: cards, setup: handover, run: |p| plan(Diagrams.sequence(p)), max_growth: Linear }),
	Bench.workload({ name: "Regional coverage", cases: cards, setup: regions, run: |p| plan(Diagrams.capabilities(p)), max_growth: Linear }),
	Bench.workload({ name: "Decision labels", cases: cards.concat([1024, 2048, 4096]), setup: scores, run: |p| plan(Diagrams.quadrants(p)), max_growth: Linear }),
	Bench.workload({ name: "Approval history", cases: cards, setup: workflow, run: replay, max_growth: Linear }),
])

## Every measured card carries a name and detail. All but the root have a connector.
expect cards.all(
	|n| {
		result = plan(Diagrams.tree(division(n)))
		result.rows.len() == n and result.marks.len() == 4 * n - 1
	},
)

## Every adjacent pair retains a link or an explicit routing diagnostic.
expect handoffs.all(
	|n| {
		graph = chain(n)
		results = [directed(graph), architecture(graph), plan(Diagrams.roadmap(shipping(n)))]
		results.all(|p| p.rows.len() == 2 * n - 1 and p.marks.len() >= 2 * n and p.marks.len() <= 6 * n + 6)
	},
)

## Each message adds five marks to two lifelines. The matrix has a row
## heading and four pairs of marks per service.
expect cards.all(
	|n| {
		events = plan(Diagrams.sequence(handover(n)))
		coverage = plan(Diagrams.capabilities(regions(n)))
		events.rows.len() == n and events.marks.len() == 5 * n + 6 and coverage.rows.len() == n and coverage.marks.len() == 9 * n + 4
	},
)

## Each point gets one label or a diagnostic. The final approval ends the path.
expect cards.all(
	|n| {
		plotted = plan(Diagrams.quadrants(scores(n)))
		run = replay(workflow(n))
		plotted.rows.len() == n and plotted.marks.len() >= n + 7 and plotted.marks.len() <= 2 * n + 7 and run.visited.len() == n and run.current == (n - 1).to_str() and run.available.is_empty()
	},
)

expect cards.all(
	|n| {
		groups = suppliers(n)
		directory = plan(Diagrams.ecosystem(groups))
		partitions = plan(Diagrams.overlaps(groups))
		changes = plan(Diagrams.changes(migration(n)))
		offers = plan(Diagrams.matrix(compare(n)))
		[directory, partitions, changes, offers].all(|p| p.rows.len() == n and p.marks.len() <= 6 * n + 8)
	},
)

expect handoffs.all(|n| lanes(chain(n)).rows.len() == 2 * n - 1)
