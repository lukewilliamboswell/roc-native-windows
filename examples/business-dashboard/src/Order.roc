import logic.Harbourline exposing [Report]
import pf.Diagrams
import pf.Plots
import pf.Viz

## The order below is synthetic. Dispatch should finish by 10:00 UTC.
## A recount takes two hours and moves the release from 09:10 to 11:10.
Order := [].{
	Settings : { retry : Bool, compact : Bool, page : Str }
	Input : Diagrams.Graph.Input
	Drawing : Diagrams.Graph.Drawing
	Result : [Waiting, Placed({ settings : Settings, drawing : Drawing }), Failed(Str)]
	Request : [Idle, Run(Settings)]

	## Warehouse and transport belong to a single fulfilment department.
	workflow : Bool -> Input
	workflow = |retry| {
		nodes = [
			Diagrams.Graph.Vertex.{ key: "intake", label: "Order intake", detail: "08:15 · received", owner: "Store" },
			Diagrams.Graph.Vertex.{ key: "stock", label: "Stock check", detail: if (retry) "08:18 · held" else "08:18 · clear", owner: "Warehouse", role: Decision },
			Diagrams.Graph.Vertex.{ key: "pick", label: "Picking", detail: if (retry) "10:35 · released" else "08:35 · released", owner: "Warehouse" },
			Diagrams.Graph.Vertex.{ key: "dispatch", label: "Dispatch", detail: if (retry) "11:10 · departed" else "09:10 · departed", owner: "Transport" },
		]
		forward = [
			Diagrams.Graph.Edge.{ key: "submit", source: "intake", target: "stock" },
			Diagrams.Graph.Edge.{ key: "reserve", source: "stock", target: "pick" },
			Diagrams.Graph.Edge.{ key: "ship", source: "pick", target: "dispatch" },
		]
		edges = if retry {
			forward.append({ key: "recount", source: "pick", target: "stock", label: "Recount", kind: Feedback })
		} else {
			forward
		}
		{ nodes, edges }
	}

	## The job owns layout. Switching page or scenario cancels stale work.
	place : Settings, Input -> Try(Drawing, Diagrams.Error)
	place = |settings, input| {
		match settings.page {
			"owners" => Diagrams.Graph.swimlanes(input)
			"services" => Diagrams.Graph.architecture(
				input,
				{
					direction: LeftToRight,
					groups: [
						{ key: "Store", label: "Storefront" },
						{ key: "Fulfilment", label: "Fulfilment" },
						{ key: "Warehouse", label: "Warehouse", parent: Parent("Fulfilment") },
						{ key: "Transport", label: "Transport", parent: Parent("Fulfilment") },
					],
				},
			)
			"network" => {
				graph = if settings.compact {
					Diagrams.Graph.collapse(input, ["Warehouse"])?
				} else {
					input
				}
				Diagrams.Graph.network(graph, { seed: 4, iterations: 48 })
			}
			_ => Diagrams.Graph.directed(input, LeftToRight)
		}
	}

	title : Str -> Str
	title = |page| match page {
		"owners" => "Team hand-offs"
		"services" => "Service ownership"
		"network" => "Service topology"
		"events" => "Dispatch messages"
		"schedule" => "Order timeline · UTC"
		"regions" => "Unfilled orders by depot"
		_ => "Dependencies"
	}

	note : Str -> Str
	note = |page| match page {
		"owners" => "Each lane follows one team. The diamond marks the stock decision."
		"services" => "Warehouse and Transport share responsibility for fulfilment."
		"network" => "Collapse Warehouse to group the stock and picking services."
		"events" => "Read top to bottom. A dashed arrow is a reply."
		"schedule" => "The diamond marks departure. Times in the detail table are UTC."
		"regions" => "Unfilled pallets per 100 requested this week. The highlighted depot faces this week’s disruption."
		_ => "Select a service and trace its upstream prerequisites or downstream impact."
	}

	## Separate the identifiers used for hit testing when the visible
	## workflow or the chosen scenario changes.
	revision : Settings -> U64
	revision = |settings| {
		page = match settings.page {
			"owners" => 0.U64
			"dependencies" => 1
			"services" => 2
			"network" => 3
			"schedule" => 4
			"regions" => 5
			_ => 6
		}
		page * 4 + (if (settings.retry) 2 else 0) + (if (settings.compact) 1 else 0)
	}

	dependency_keys : { settings : Settings, key : Str, upstream : Bool } -> List(Str)
	dependency_keys = |props| {
		settings = props.settings
		full = workflow(settings.retry)
		visible = if settings.page == "network" and settings.compact {
			Diagrams.Graph.collapse(full, ["Warehouse"]) ?? full
		} else {
			full
		}
		key = match visible.edges.find_first(|edge| edge.key == props.key) {
			Ok(edge) => if (props.upstream) edge.target else edge.source
			Err(_) => props.key
		}
		Diagrams.Graph.trace(
			visible,
			{ key, direction: if (props.upstream) Upstream else Downstream },
		) ?? [props.key]
	}

	summary : Bool -> Str
	summary = |retry| match Diagrams.Graph.loops(workflow(retry)) {
		Ok([]) => "No retry loop"
		Ok(_) => "Retry loop · Stock check and Picking"
		Err(_) => "Check workflow links"
	}

	heading : { key : Str, page : Str, retry : Bool } -> Str
	heading = |props| {
		graph = workflow(props.retry)
		match graph.nodes.find_first(|node| node.key == props.key) {
			Ok(node) => "${node.label} · ${node.owner} · ${node.detail}"
			Err(_) => match graph.edges.find_first(|link| link.key == props.key) {
				Ok(edge) => "${edge.source} → ${edge.target}"
				Err(_) => if (props.page == "regions") "Select a territory" else "Select a service"
			}
		}
	}

	sequence : Bool -> Try(Viz.Plan, Diagrams.Error)
	sequence = |retry| {
		initial = [Diagrams.Message.{ key: "submit", source: "Store", target: "Warehouse", label: "Reserve order #7184", time: "08:15" }]
		events = if retry {
			initial.append({ key: "recount", source: "Warehouse", target: "Warehouse", label: "Recount six cartons", time: "08:18" })
		} else {
			initial
		}
		Diagrams.sequence({
			title: title("events"),
			participants: [{ key: "Store", label: "Store" }, { key: "Warehouse", label: "Warehouse" }, { key: "Transport", label: "Transport" }],
			messages: events.append({ key: "reserve", source: "Warehouse", target: "Store", label: "Confirmed", time: if (retry) "10:35" else "08:35", style: Reply })
				.append({ key: "ship", source: "Warehouse", target: "Transport", label: "Collect order", time: if (retry) "10:42" else "08:42" })
				.append({ key: "dispatch", source: "Transport", target: "Store", label: "Departed", time: if (retry) "11:10" else "09:10", style: Reply }),
		})
	}

	timeline : Bool -> Try(Viz.Plan, Diagrams.Error)
	timeline = |retry| {
		delay = if retry {
			120.I64
		} else {
			0.I64
		}
		minute = 60000.I64
		Diagrams.roadmap({
			title: title("schedule"),
			tasks: [
				{ key: "intake", owner: "Store", label: "Order intake", start_ms: 495 * minute, end_ms: 498 * minute },
				{ key: "stock", owner: "Warehouse", label: "Stock check", start_ms: 498 * minute, end_ms: (515 + delay) * minute },
				{ key: "pick", owner: "Warehouse", label: "Picking", start_ms: (515 + delay) * minute, end_ms: (550 + delay) * minute },
				{ key: "dispatch", owner: "Transport", label: "Dispatch", kind: Milestone, start_ms: (550 + delay) * minute, end_ms: (550 + delay) * minute },
			],
			dependencies: [
				{ key: "submit", source: "intake", target: "stock" },
				{ key: "reserve", source: "stock", target: "pick" },
				{ key: "ship", source: "pick", target: "dispatch" },
			],
		})
	}

	territories : Report -> Try(Viz.Plan, Plots.Error)
	territories = |report| {
		shortfall = |key| match report.routes.find_first(|r| r.key == key) {
			Ok(r) => Value((r.demand - r.delivered).to_f64())
			Err(_) => Missing("No dispatch data")
		}
		populations = report.routes.fold(Dict.empty(), |acc, r| acc.insert(r.key, r.demand.to_f64()))
		Plots.choropleth({
			frame: { title: title("regions"), width: 680.0, height: 334.0 },
			regions: [
				{ key: "north", label: "North Quay", value: shortfall("north"), polygon: [{ x: 4, y: 3 }, { x: 12, y: 0 }, { x: 14, y: 8 }, { x: 11, y: 14 }, { x: 0, y: 12 }] },
				{ key: "central", label: "Central Market", value: shortfall("central"), polygon: [{ x: 12, y: 0 }, { x: 20, y: 2 }, { x: 23, y: 9 }, { x: 14, y: 8 }] },
				{ key: "south", label: "South Bay", value: shortfall("south"), polygon: [{ x: 14, y: 8 }, { x: 23, y: 9 }, { x: 25, y: 15 }, { x: 11, y: 14 }] },
			],
			breaks: [2, 4, 6, 8],
			normalize: Per({ populations, basis: 100, unit: "pallets" }),
			labels: CalloutRail,
			symbols: Proportional({ max_radius: 18.0 }),
			emphasis: [report.affected],
		})
	}
}

## Removing the recount resolves the only loop and returns dispatch to 09:10.
expect {
	Order.summary(Bool.False) == "No retry loop"
		and Order.heading({ key: "dispatch", page: "schedule", retry: Bool.False }).contains("09:10")
		and Order.heading({ key: "dispatch", page: "schedule", retry: Bool.True }).contains("11:10")
		and Order.dependency_keys({ key: "stock", settings: { retry: Bool.True, compact: Bool.False, page: "owners" }, upstream: Bool.True }).contains("pick")
}
