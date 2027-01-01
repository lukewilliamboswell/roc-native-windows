import logic.Harbourline
import pf.Charts
import pf.Diagrams
import pf.Format
import pf.Plots
import pf.SignalsUi as Ui
import pf.Viz

## Rank the current investments alongside last quarter’s cold-chain pilot.
Analytics := [].{
	Settings : { weight : I32, threshold : I32, filter : Str }

	initial : { category : Str, report : Str, settings : Settings, revision : U64 }
	initial = { category: "committee", report: "priority", settings: { weight: 50, threshold: 76, filter: "all" }, revision: 0 }

	categories : List(Str)
	categories = ["committee", "budget", "customers", "delivery", "network"]

	reports : Str -> List(Ui.Choice)
	reports = |category| match category {
		"committee" => [
			{ key: "priority", label: "Impact and readiness" },
			{ key: "scorecard", label: "Investment scorecard" },
			{ key: "sensitivity", label: "Weight sensitivity" },
			{ key: "ranges", label: "Alternatives in rank order" },
			{ key: "cost", label: "Cost per pallet" },
		]
		"budget" => [
			{ key: "mix", label: "Spend by workstream" },
			{ key: "indicators", label: "Funding indicators" },
			{ key: "variance", label: "Funding variance" },
			{ key: "tree", label: "Allocation by project" },
			{ key: "shares", label: "Workstream shares" },
			{ key: "balance", label: "Trailer break-even" },
			{ key: "fuel", label: "Diesel contract prices" },
		]
		"customers" => [
			{ key: "signup", label: "Pilot sign-ups" },
			{ key: "retention", label: "Repeat usage" },
			{ key: "survey", label: "Customer feedback" },
			{ key: "incidents", label: "Sources of support tickets" },
			{ key: "regions", label: "Demand by territory" },
		]
		"delivery" => [
			{ key: "forecast", label: "Delivery forecast" },
			{ key: "panels", label: "Weekly cold pickups" },
			{ key: "effects", label: "Pilot effects" },
			{ key: "density", label: "Travel time density" },
			{ key: "spread", label: "Individual routes" },
			{ key: "swarm", label: "Travel time clusters" },
			{ key: "cdf", label: "Share delivered by time" },
			{ key: "quantile", label: "Service time percentiles" },
			{ key: "calendar", label: "Daily late arrivals" },
		]
		_ => [
			{ key: "flow", label: "Shipment routing" },
			{ key: "channels", label: "Rerouted volume" },
			{ key: "links", label: "Depot connections" },
		]
	}

	first_report : Str -> Str
	first_report = |category| Analytics.reports(category).first().map_ok(|o| o.key) ?? crash "a review section requires at least one report"

	score_label : Harbourline.Initiative, I32 -> Str
	score_label = |project, weight| Format.number(Harbourline.score(project, weight).to_f64() / 100, {})

	summary : Analytics.Settings -> Str
	summary = |settings| {
		ordered = Harbourline.ranked(settings)
		match ordered {
			[only] => "1 proposal · ${only.name} at ${Analytics.score_label(only, settings.weight)}/100"
			[leader, ..] => "${ordered.len().to_str()} proposals · ${leader.name} leads at ${Analytics.score_label(leader, settings.weight)}/100"
			[] => "No proposal in this quadrant. Try another threshold."
		}
	}

	## Original and negotiated costs relative to $70k fleet, $35k systems and $15k cover allowances.
	spending : Charts.BarSceneProps
	spending = {
		title: "Funding variance",
		description: "First bid (top) and revised request (bottom) minus allocation, in $k. Negative values leave funds available.",
		orientation: HorizontalBars,
		width: 680,
		height: 320,
		categories: ["Refrigeration", "Systems", "Cover"],
		category_keys: ["cold", "systems", "cover"],
		series: [
			{ key: "bid", label: "First bid", values: [65, 4, 36] },
			{ key: "ask", label: "Revised", values: [55, 0, 30] },
		],
	}

	## Regenerate geometry only when the report, filter or weights change.
	plan : { category : Str, report : Str, settings : Analytics.Settings, revision : U64 } -> Viz.Plan
	plan = |model| {
		topic = Analytics.reports(model.category).find_first(|choice| choice.key == model.report) ?? crash "report and section must match"
		frame : Plots.Frame
		frame = { title: topic.label, revision: model.revision, width: 680, height: 320 }
		if model.report == "variance" {
			return Charts.bar_plan({ ..Analytics.spending, revision: model.revision }) ?? crash "invalid workstream budgets"
		}
		if model.category == "committee" {
			return committee(frame, model)
		}
		match evidence(frame, model.report) {
			Ok(result) => result
			Err(problem) => crash "invalid bundled pilot data · ${Str.inspect(problem)}"
		}
	}

	row_detail : Viz.Plan, Viz.Pick -> Str
	row_detail = |chart, pick| {
		key = Viz.key(pick)
		if key.is_empty() {
			return "Select a mark or table row to inspect its values."
		}
		match chart.rows.find_first(|row| row.key == key) {
			Ok(row) => {
				values = row.cells.map_with_index(|cell, i| "${chart.columns.get(i) ?? "Value"} ${cell}")
				"${row.label} · ${Str.join_with(values, "  /  ")}"
			}
			Err(_) => chart.marks.find_first(|m| m.key == key).map_ok(|m| m.label) ?? "Selection outside the current filter"
		}
	}
}

committee : Plots.Frame, { category : Str, report : Str, settings : Analytics.Settings, revision : U64 } -> Viz.Plan
committee = |frame, model| {
	settings = model.settings
	ordered = Harbourline.ranked(settings)
	if ordered.is_empty() {
		return Viz.Plan.{ title: frame.title, width: frame.width, height: frame.height, revision: frame.revision, description: "Change the quadrant or threshold", marks: [Viz.Mark.{ shape: Text({ x: 340, y: 160, text: "No proposals match the current filter." }), token: "@viz.label" }] }
	}
	if model.report == "scorecard" {
		standard : Plots.Participant
		standard = { key: "standard", label: "Target", role: Benchmark, readings: [{ metric: "score", value: Value(70) }, { metric: "cost", value: Value(50) }, { metric: "impact", value: Value(75) }, { metric: "ready", value: Value(3) }, { metric: "trial", value: History([Value(70), Value(70), Value(70), Value(70), Value(70)]) }] }
		peers : List(Plots.Participant)
		peers = ordered.map(
			|project| {
				trials = [0.I32, 25, 50, 75, 100].map(|weight| Value(Harbourline.score(project, weight).to_f64() / 100))
				{ key: project.key, label: project.name, role: Peer, readings: [{ metric: "score", value: Value(Harbourline.score(project, settings.weight).to_f64() / 100) }, { metric: "cost", value: Value(project.cost.to_f64() / 1000) }, { metric: "impact", value: Value(project.impact.to_f64()) }, { metric: "ready", value: Value(((project.readiness + 12) // 25).to_f64()) }, { metric: "trial", value: History(trials) }] }
			},
		)
		card = Plots.scorecard({
			frame,
			measures: [
				{ key: "score", label: "Score", unit: "pts", encoding: Number, direction: HigherBetter },
				{ key: "cost", label: "Cost", unit: "$k", encoding: RankHeatmap, direction: LowerBetter },
				{ key: "impact", label: "Impact", unit: "pts", encoding: Magnitude, direction: HigherBetter },
				{ key: "ready", label: "Readiness", unit: "level", encoding: Quarters, direction: HigherBetter },
				{ key: "trial", label: "Scenarios", unit: "pts", encoding: Sparkline, direction: HigherBetter },
			],
			participants: [standard].concat(peers),
			order: BestFirst("score"),
		}) ?? crash "invalid committee scores"
		return { ..card, description: "† Target excluded from ranks. Scenarios vary impact weight from 0 to 100% in 25-point steps." }
	}
	if model.report == "priority" {
		threshold = settings.threshold.to_f64()
		mapped = Diagrams.quadrants({
			title: frame.title,
			width: frame.width,
			height: frame.height,
			revision: frame.revision,
			items: ordered.map(|p| { key: p.key, label: p.name, x: p.readiness.to_f64(), y: p.impact.to_f64() }),
			x_axis: { label: "Readiness", min: threshold.min(50), max: 100, threshold },
			y_axis: { label: "Impact", min: threshold.min(50), max: 100, threshold },
		}) ?? crash "invalid score outside 0 to 100"
		rows = ordered.map(|p| Viz.Row.{ key: p.key, label: p.name, cells: [Analytics.score_label(p, settings.weight), p.impact.to_str(), p.readiness.to_str()] })
		return { ..mapped, description: "Weighted score out of 100. Both thresholds include their boundary.", columns: ["Score", "Impact", "Readiness"], rows }
	}
	if model.report == "cost" {
		return Plots.cost_curve({ frame, unit: "pallets", price: Price(2.5), items: ordered.map(|p| { key: p.key, label: p.name, unit_cost: p.cost.to_f64() / annual_volume(p.key), volume: annual_volume(p.key) }) }) ?? crash "invalid pallet counts"
	}
	# Compare the score change for the same two weighting policies, holding the project fixed.
	settings_low = (settings.weight - 20).max(0)
	settings_high = (settings.weight + 20).min(100)
	scenarios = ordered.map(
		|project| {
			base = Harbourline.score(project, settings.weight)
			{ key: project.key, label: project.name, low_case: (Harbourline.score(project, settings_low) - base).to_f64() / 100, high_case: (Harbourline.score(project, settings_high) - base).to_f64() / 100 }
		},
	)
	display = if model.report == "sensitivity" {
		Plots.tornado({ frame, baseline: 0, scenarios })
	} else {
		Plots.scenario_ranges({ frame, baseline: 0, scenarios })
	}
	chart = display ?? crash "invalid proposal scores"
	{ ..chart, description: "Score change at ${settings_low.to_str()}% impact (top) and ${settings_high.to_str()}% impact (bottom), in points." }
}

evidence : Plots.Frame, Str -> Try(Viz.Plan, Plots.Error)
evidence = |frame, key| match key {
	"indicators" => Plots.kpi_strip({
		frame,
		indicators: [
			{ key: "ask", label: "Funding request", unit: "$k", current: Value(205), benchmark: Value(120), direction: LowerBetter },
			{ key: "trials", label: "First deliveries", unit: "accounts", current: Value(3100), benchmark: Value(3000), direction: HigherBetter },
			{ key: "repeat", label: "Repeat users", unit: "accounts", current: Value(1840), benchmark: Value(1800), direction: HigherBetter },
			{ key: "price", label: "June diesel", unit: "¢/L", current: Value(174), benchmark: Value(180), direction: LowerBetter },
		],
	})
	"mix" => Plots.marimekko({ frame, segments })
	"tree" => Plots.treemap({ frame, segments })
	"shares" => Plots.nested_shares({ frame, segments })
	"balance" => Plots.break_even({ frame, fixed_cost: 70000, unit_cost: 66, unit_price: 94, capacity: 2808 })
	"fuel" => Plots.candles({
		frame,
		periods: [
			{ key: "jan", label: "Jan", time: 1, open: 185, high: 193, low: 172, close: 179 },
			{ key: "feb", label: "Feb", time: 2, open: 179, high: 199, low: 176, close: 196 },
			{ key: "mar", label: "Mar", time: 3, open: 196, high: 201, low: 185, close: 192 },
			{ key: "apr", label: "Apr", time: 4, open: 192, high: 196, low: 177, close: 182 },
			{ key: "may", label: "May", time: 5, open: 182, high: 189, low: 165, close: 177 },
			{ key: "jun", label: "Jun", time: 6, open: 177, high: 181, low: 157, close: 174 },
		],
	})
	"signup" => Plots.funnel({
		frame,
		eligible: 12000,
		period: "Q2 · accounts",
		stages: [
			{ key: "invited", label: "Invited", count: 12000 },
			{ key: "opened", label: "Opened", count: 8700 },
			{ key: "enrolled", label: "Signed up", count: 4490 },
			{ key: "delivery", label: "First delivery", count: 3100 },
			{ key: "repeat", label: "Used twice", count: 1840 },
		],
	})
	"retention" => Plots.retention({
		frame,
		periods: ["First month", "Month 2", "Month 3"],
		cohorts: [
			{ key: "apr", label: "April", eligible: 1300, periods: [Count(1300), Count(915), Count(820)] },
			{ key: "may", label: "May", eligible: 1120, periods: [Count(1120), Count(763)] },
			{ key: "jun", label: "June", eligible: 680, periods: [Count(680)] },
		],
	})
	"survey" => Plots.survey({
		frame,
		period: "June",
		questions: [
			{ key: "close", label: "Convenient", eligible: 680, agree: 413, neutral: 58, disagree: 93 },
			{ key: "intuitive", label: "Clear prompts", eligible: 680, agree: 331, neutral: 96, disagree: 130 },
			{ key: "trust", label: "Secure", eligible: 680, agree: 465, neutral: 38, disagree: 44 },
			{ key: "returns", label: "Easy returns", eligible: 680, agree: 184, neutral: 132, disagree: 202 },
		],
	})
	"incidents" => Plots.pareto({
		frame,
		causes: [
			{ key: "pin", label: "Lost PIN", count: 82 },
			{ key: "size", label: "Cold room full", count: 94 },
			{ key: "fault", label: "Fault", count: 21 },
			{ key: "return", label: "Returns", count: 142 },
			{ key: "route", label: "Misroute", count: 33 },
			{ key: "late", label: "Delay", count: 64 },
		],
	})
	"regions" => Plots.choropleth({
		frame,
		labels: CalloutRail,
		breaks: [15, 25, 35],
		emphasis: ["east"],
		normalize: Per({ basis: 100, unit: "invitations", populations: Dict.empty().insert("east", 2600).insert("south", 4200).insert("central", 3600).insert("north", 1600) }),
		regions: [
			{ key: "north", label: "North", polygon: [{ x: 20, y: 0 }, { x: 75, y: 4 }, { x: 72, y: 36 }, { x: 28, y: 30 }], value: Value(220) },
			{ key: "south", label: "South", polygon: [{ x: 28, y: 30 }, { x: 50, y: 33 }, { x: 40, y: 70 }, { x: 9, y: 78 }, { x: 0, y: 44 }], value: Value(980) },
			{ key: "central", label: "Central", polygon: [{ x: 50, y: 33 }, { x: 72, y: 36 }, { x: 70, y: 90 }, { x: 40, y: 70 }], value: Value(920) },
			{ key: "east", label: "East", polygon: [{ x: 72, y: 36 }, { x: 75, y: 4 }, { x: 100, y: 35 }, { x: 96, y: 62 }, { x: 70, y: 90 }], value: Value(980) },
		],
	})
	"panels" => Plots.small_multiples({
		frame,
		panels: [
			pickups("central", "Central", [54, 62, 57, 84, 80, 110, 113]),
			pickups("south", "South", [98, 109, 117, 119, 146, 123, 148]),
		],
	})
	"effects" => Plots.forest({
		frame,
		reference: 0,
		estimator: "Minutes saved",
		studies: [
			{ key: "locker", label: "Cold pickup", n: 78, estimate: 4.2, low: 2.9, high: 6.4 },
			{ key: "scanning", label: "New scanners", n: 128, estimate: 1.0, low: -0.2, high: 2.4 },
			{ key: "planning", label: "Route planner", n: 206, estimate: 6.9, low: 4.3, high: 9.5 },
			{ key: "notify", label: "Early alerts", n: 166, estimate: 3.1, low: 0.9, high: 4.1 },
		],
	})
	"forecast" => Plots.trend({ frame, unit: "Minutes", levels: [0.5, 0.9], limits: Control({ low: 20, high: 60 }), events: [{ label: "Pilot", x: 4 }], windows: [{ start: 6, end: 9, label: "Forecast" }], panels: [route_panel("central", "Central", 38), route_panel("south", "South", 48)] })
	"density" => Plots.violin({ frame, samples: routes })
	"spread" => Plots.strip({ frame, samples: routes })
	"swarm" => Plots.beeswarm({ frame, samples: routes })
	"cdf" => Plots.cumulative({ frame, sample: pilot })
	"quantile" => Plots.quantile({ frame, sample: pilot })
	"calendar" => Plots.calendar({ frame, days: arrivals })
	"flow" => Plots.sankey({ frame, unit: "Pallets", nodes, edges })
	"channels" => Plots.alluvial({ frame, unit: "Pallets", nodes, edges })
	"links" => Plots.flow_map({
		flow: { frame, unit: "Pallets", nodes, edges },
		positions: Dict.empty().insert("store", { x: 0, y: 12 }).insert("online", { x: 4, y: 43 }).insert("south", { x: 35, y: 8 })
			.insert("central", { x: 49, y: 52 }).insert("home", { x: 95, y: 20 }).insert("locker", { x: 78, y: 62 }),
	})
	_ => crash "unknown pilot report"
}

## Annual pallet throughput served by each installation in the pilot study.
annual_volume : Str -> F64
annual_volume = |key| match key {
	"fleet" => 24000
	"chillers" => 41000
	"routing" => 48000
	_ => 12000
}

segments : List(Plots.Segment)
segments = [
	{ key: "cold", label: "Refrigeration", volume: 125, parts: [{ key: "fleet", label: "Trailers", volume: 70 }, { key: "chillers", label: "Chillers", volume: 55 }] },
	{ key: "systems", label: "Systems", volume: 35, parts: [{ key: "routing", label: "Dispatch", volume: 35 }] },
	{ key: "cover", label: "Cover", volume: 45, parts: [{ key: "standby", label: "Carriers", volume: 45 }] },
]

nodes : List(Plots.Junction)
nodes = [
	{ key: "store", label: "Retail", stage: 0, role: Source },
	{ key: "online", label: "Online", stage: 0, role: Source },
	{ key: "south", label: "South", stage: 1, role: Transfer },
	{ key: "central", label: "Central", stage: 1, role: Transfer },
	{ key: "home", label: "Home", stage: 2, role: Sink },
	{ key: "locker", label: "Collection", stage: 2, role: Sink },
]

edges : List(Plots.Transfer)
edges = [
	{ key: "sw", from: "store", to: "south", volume: 600 },
	{ key: "sc", from: "store", to: "central", volume: 300 },
	{ key: "ow", from: "online", to: "south", volume: 450 },
	{ key: "oc", from: "online", to: "central", volume: 1750 },
	{ key: "wh", from: "south", to: "home", volume: 190 },
	{ key: "wl", from: "south", to: "locker", volume: 860 },
	{ key: "ch", from: "central", to: "home", volume: 1490 },
	{ key: "cl", from: "central", to: "locker", volume: 560 },
]

pickups : Str, Str, List(F64) -> Plots.Panel
pickups = |key, label, values| {
	periods = values.map_with_index(|n, i| { key: "${key}-${i.to_str()}", label: "${label} · W${(i + 1).to_str()}", x: (i + 1).to_f64(), value: Observed(n) })
	{ series: { key, label, periods }, unit: "Pallets", calendar: "Pilot week" }
}

route_panel : Str, Str, F64 -> Plots.Series
route_panel = |key, label, base| {
	periods = [8.0.F64, 12, 10, 5, 2, 3, 1, 0, -1].map_with_index(
		|delta, i| {
			value = base + delta
			{ key: "${key}-${i.to_str()}", label: "${label} · W${(i + 1).to_str()}", x: (i + 1).to_f64(), value: if (i < 6) Observed(value) else Forecast({ estimate: value, intervals: [{ low: value - 3, high: value + 3 }, { low: value - 7, high: value + 7 }] }) }
		},
	)
	{ key, label, periods }
}

pilot : Plots.Sample
pilot = { key: "pilot", label: "Pilot minutes", observations: observations("pilot", [28, 29, 29, 30, 31, 32, 32, 32, 33, 35, 35, 35, 36, 38, 40, 44, 46, 47, 54, 65]) }

routes : List(Plots.Sample)
routes = [{ key: "baseline", label: "Previous", observations: observations("base", [36, 37, 39, 40, 42, 42, 43, 43, 43, 44, 45, 46, 47, 49, 53, 58, 60, 61, 63, 69]) }, pilot]

observations : Str, List(F64) -> List(Plots.Observation)
observations = |group, values| values.map_with_index(|value, i| { key: "${group}-${(i + 1).to_str()}", value })

arrivals : List(Plots.CalendarDay)
arrivals = [1.U64, 3, 6, 7, 3, 5, 6, 0, 4, 1, 2, 3, 5, 2, 3, 2, 1, 1, 2, 4, 2, 1, 1, 0, 3, 2, 1, 0, 1, 3, 5, 5, 6, 1, 0].map_with_index(|n, i| { key: "day-${i.to_str()}", unix_day: 20605.I64 + i.to_i64_wrap(), value: if (i == 14) Missing("Depot closed") else Value(n.to_f64()) })

## Standalone charts retain the same ordered, readable data as the live view.
expect {
	Analytics.categories.all(
		|category| Analytics.reports(category).all(
			|topic| {
				p = Analytics.plan({ ..Analytics.initial, category, report: topic.key })
				!p.marks.is_empty() and !p.rows.is_empty() and p.rows.all(|r| r.cells.len() == p.columns.len()) and Viz.svg(p).contains("<svg")
			},
		),
	)
}
