import logic.Harbourline exposing [Game, Plan, Report]
import Desk
import Outlook
import pf.Signals as Engine exposing [Elem, Signal]
import pf.Format
import pf.SignalsUi as Ui
import pf.Viz

cells = Desk.cells

Operations := [].{
	display_percent : I32 -> Str
	display_percent = |value| Format.percent(value.to_f64() / 10000, { decimals: 2 })
	money : I32 -> Str
	money = |amount| Format.currency(amount.to_f64(), { decimals: 0 })

	overview : () -> Elem(Engine.StoreRoot(_))
	overview = || Ui.vstack(
		{ align: Stretch, spacing: 12 },
		[
			metrics(),
			Ui.hstack(
				{ align: Stretch, spacing: 12, stack_below: 960 },
				[
					Ui.flex(8, Ui.vstack({ align: Stretch, spacing: 12 }, [demand(), depots()])),
					Ui.flex(5, decisions()),
				],
			),
			quarter(),
		],
	)

	history : () -> Elem(Engine.StoreRoot(_))
	history = || Ui.vstack({ align: Stretch, spacing: 12 }, [quarter(), ledger()])
}

percent : I32 -> Str
percent = Operations.display_percent

number : I32 -> Str
number = |n| Format.integer(n.to_i64(), {})

card : List(Elem(ctx)) -> Elem(ctx)
card = |content| Ui.panel({ surface: Elevated, border: Subtle, radius: 8, padding: 14, width: Fill }, Ui.vstack({ align: Stretch, spacing: 8 }, content))

metric : Str, Signal(ctx, Str), Signal(ctx, Str) -> Elem(ctx)
metric = |name, value, message| Ui.panel(
	{ surface: Elevated, border: Subtle, radius: 8, padding: Axes({ x: 16, y: 10 }), width: Fill },
	Ui.vstack(
		{ spacing: 2, align: Stretch },
		[
			Ui.text_with(Engine.const(name), { style: BodyStrong, tone: SecondaryText }),
			Ui.text_with(value, { style: Title, numerals: Tabular }),
			Ui.text_with(message, { style: Caption, tone: SecondaryText, numerals: Tabular }),
		],
	),
)

metrics : () -> Elem(Engine.StoreRoot(_))
metrics = || {
	report = cells.report.signal()
	cards = [
		metric("Service level", report.map(|r| percent(r.service)), report.map(|r| "${number(r.delivered)} of ${number(r.demand)} pallets delivered")),
		metric("Operating margin", report.map(|r| percent(r.margin)), report.map(|r| "${Operations.money(r.profit)} profit on ${Operations.money(r.revenue)} revenue")),
		metric("Spoilage", report.map(|r| "${number(r.losses)} pallets"), report.map(|r| "${Operations.money(r.write_off)} written off")),
		metric("Service risk", report.map(|r| percent(r.risk)), report.map(|r| "${(r.risk // 250).to_str()} of 40 scenarios miss 95% service")),
	]
	Engine.when(cells.breakpoint.signal().map(|bp| bp == Compact or bp == Medium), || Ui.grid({ columns: AutoFill({ min_width: 236 }) }, cards), || Ui.grid({ columns: FixedColumns(4) }, cards))
}

quarter : () -> Elem(Engine.StoreRoot(_))
quarter = || {
	game = cells.game.signal()
	card([
		Ui.hstack(
			{ align: Center, stack_below: 700 },
			[
				Ui.text_with(game.map(|g| if (g.finished) (if (g.won) "Quarter won" else "Quarter closed · targets missed") else "Quarter targets"), { style: Subtitle }),
				Ui.spacer(),
				Ui.text_with(game.map(|g| "Scenario ${g.seed.to_str()}  ·  ${g.history.len().to_str()} weeks closed"), { tone: SecondaryText }),
			],
		),
		Ui.text("Deliver at least 95% of demand, earn a 14% operating margin and lose no more than 145 pallets in 13 weeks."),
		Engine.when(game.map(|g| g.history.is_empty()), || Ui.text_with("Change the plan to compare forecasts. Advance week to commit decisions and see actual demand.", { tone: SecondaryText }), || Ui.text_with(game.map(|g| "Delivered ${percent(g.service)}    ·    Margin ${percent(g.margin)}    ·    Lost ${number(g.losses)} pallets    ·    Profit ${Operations.money(g.profit)}"), { style: BodyStrong, numerals: Tabular })),
	])
}

State : { game : Game, plan : Plan }

options : Str, (Plan -> Str), (Plan, Str -> Plan), Signal(Engine.StoreRoot(_), List(Ui.Choice)) -> Elem(Engine.StoreRoot(_))
options = |label, key, change, choices| {
	state : Signal(_, State)
	state = { game: cells.game.signal(), plan: cells.plan.signal() }.Signal
	Ui.combo_box(
		{
			label: Engine.const(label),
			width: Fill,
			enabled: state.map(|s| !s.game.finished),
			selected: state.map(|s| Selected(key(s.plan))),
			on_select: Engine.handle_by(
				state,
				|s, selection| match selection {
					Selected(value) => Desk.plan_writes(s.game, change(s.plan, value))
					NoSelection => []
				},
			),
		},
		Ui.options_s(choices),
	)
}

decisions : () -> Elem(Engine.StoreRoot(_))
decisions = || {
	game = cells.game.signal()
	plan = cells.plan.signal()
	report = cells.report.signal()
	state = { game, plan }.Signal
	card([
		Ui.hstack(
			{ align: Center },
			[
				Ui.text_with("Weekly decisions", { style: Subtitle }),
				Ui.spacer(),
				Ui.button("Clear plan", { emphasis: Subtle, enabled: game.map(|g| !g.finished), on_press: Engine.handle_by(game, |g, _| Desk.plan_writes(g, Harbourline.default_plan)) }),
			],
		),
		Ui.panel(
			{ surface: AccentTint, width: Fill, padding: 10, radius: 6 },
			Ui.vstack(
				{ align: Stretch, spacing: 3 },
				[
					Ui.text_with(report.map(|r| r.incident), { style: BodyStrong }),
					Ui.text(report.map(|r| r.detail)),
				],
			),
		),
		options(
			"Incident response",
			|p| p.response,
			|p, response| { ..p, response },
			Engine.const([
				{ key: "monitor", label: "Monitor only  ·  $0" },
				{ key: "reroute", label: "Reroute  ·  $2,200" },
				{ key: "expedite", label: "Expedite  ·  $5,000" },
			]),
		),
		Ui.text_with(
			plan.map(
				|p| match p.response {
					"reroute" => "Halve lost capacity and spoilage from the incident."
					"expedite" => "Avoid both incident losses this week."
					_ => "Accept the disruption without extra operating expense."
				},
			),
			{ style: Caption, tone: SecondaryText },
		),
		options(
			"Capacity priority",
			|p| p.priority,
			|p, priority| { ..p, priority },
			Engine.const([
				{ key: "balanced", label: "Balanced across depots" },
				{ key: "north", label: "North Quay  ·  +24 spaces" },
				{ key: "central", label: "Central Market  ·  +24 spaces" },
				{ key: "south", label: "South Bay  ·  +24 spaces" },
			]),
		),
		Ui.text_with("Priority transfers 12 spaces from each other depot.", { style: Caption, tone: SecondaryText }),
		Ui.hstack(
			{ align: Center },
			[
				Ui.text_with("Overtime shifts", { style: BodyStrong }),
				Ui.spacer(),
				Ui.text_with(report.map(|r| "${r.plan.overtime.to_str()}  ·  ${Operations.money(r.overtime_cost)}"), { numerals: Tabular }),
			],
		),
		Ui.slider(plan.map(|p| p.overtime), { label: "Overtime shifts", label_visibility: AccessibleOnly, range: { min: 0, max: 3 }, enabled: game.map(|g| !g.finished), on_change: Engine.handle_by(state, |s, overtime| Desk.plan_writes(s.game, { ..s.plan, overtime })) }),
		Ui.text_with("Each shift adds 36 spaces across the network for $2,100.", { style: Caption, tone: SecondaryText }),
		Ui.divider({}),
		options(
			"Capital project",
			|p| p.project,
			|p, project| { ..p, project },
			game.map(
				|g| {
					available = Harbourline.initiatives.keep_if(|i| !g.funded.contains(i.key) or (g.finished and g.history.last().map_ok(|r| r.plan.project) == Ok(i.key)))
					[{ key: "none", label: "Hold capital" }].concat(available.map(|i| { key: i.key, label: "${i.name}  ·  ${Operations.money(i.cost)}" }))
				},
			),
		),
		Ui.text_with(plan.map(|p| Harbourline.initiatives.find_first(|i| i.key == p.project).map_ok(|i| i.effect) ?? "Invest once for benefits from this week through quarter end."), { tone: SecondaryText }),
		Engine.when(
			report.map(|r| r.approval == Approved),
			|| Ui.text_with(
				state.map2(report, |s, r| "Capital after close    ${Operations.money(if (s.game.finished) s.game.budget else s.game.budget - r.spend)}"),
				{ style: BodyStrong, numerals: Tabular },
			),
			|| Ui.text_with(
				report.map(
					|r| match r.approval {
						Approved => ""
						Rejected(InvalidShifts) => "Choose between zero and three extra shifts."
						Rejected(InvalidPriority) => "Choose a dispatch priority."
						Rejected(InvalidResponse) => "Choose an incident response."
						Rejected(UnknownProject) => "Choose an available initiative."
						Rejected(AlreadyFunded(name)) => "${name} is already funded."
						Rejected(OverBudget(name)) => "${name} exceeds the remaining capital budget."
					},
				),
				{ tone: CriticalText, style: BodyStrong },
			),
		),
	])
}

demand : () -> Elem(Engine.StoreRoot(_))
demand = || {
	report = cells.report.signal()
	forecast = { game: cells.game.signal(), report, outlook: cells.outlook.signal() }.Signal.map(|s| Outlook.plot(s.game, s.report, s.outlook))
	selection = cells.week.signal()
	card([
		Ui.hstack(
			{ align: Center, stack_below: 530 },
			[
				Ui.text_with("Demand outlook", { style: Subtitle }),
				Ui.spacer(),
				Ui.text_with(report.map(|r| "Capacity    ${number(r.capacity)} pallets"), { style: BodyStrong, tone: CriticalText, numerals: Tabular }),
			],
		),
		Ui.text_with("Orders by week  ·  Dashed forecast and 80% range  ·  Red line shows this week’s capacity", { style: Caption, tone: SecondaryText }),
		Engine.when(cells.breakpoint.signal().map(|bp| bp == Compact), || Ui.text(report.map(|r| "Demand range    ${number(r.low)} to ${number(r.high)} pallets")), || Viz.signals_view({ plan: forecast, test_id: "demand", reference: "demand", height: Fixed(185), selection: Controlled({ value: selection, on_change: Engine.handle(|pick| [cells.week.set(pick)]) }) })),
		Ui.status_text(
			{ selection, report, game: cells.game.signal(), outlook: cells.outlook.signal() }.Signal.map(
				|s| {
					past = s.game.history.find_first(|r| r.week.to_str() == Viz.key(s.selection))
					match past {
						Ok(r) => "Week ${r.week.to_str()} actual    ${number(r.demand)} ordered   ·   ${number(r.delivered)} delivered   ·   ${Operations.money(r.profit)} profit"
						Err(_) => {
							future = s.outlook.find_first(|b| b.week.to_str() == Viz.key(s.selection))
							match future {
								Ok(b) => "Week ${b.week.to_str()}    ${number(b.demand)} booked   ·   P10–P90    ${number(b.low)}–${number(b.high)} pallets"
								Err(_) => "40 scenarios    ·    P10–P90    ${number(s.report.low)}–${number(s.report.high)} pallets   ·   SD ${number(s.report.deviation)}"
							}
						}
					}
				},
			),
			{ text: { style: BodyStrong, numerals: Tabular } },
		),
	])
}

depots : () -> Elem(Engine.StoreRoot(_))
depots = || {
	report = cells.report.signal()
	selection = cells.route.signal()
	route = report.map2(selection, |r, pick| r.routes.find_first(|item| item.key == Viz.key(pick)) ?? (r.routes.first() ?? crash "three depots"))
	card([
		Ui.hstack(
			{ align: Center, stack_below: 500 },
			[
				Ui.text_with("Depot allocation", { style: Subtitle }),
				Ui.spacer(),
				Ui.combo_box(
					{
						label: "Inspect depot",
						label_visibility: AccessibleOnly,
						width: Fixed(170),
						selected: route.map(|r| Selected(r.key)),
						on_select: Engine.handle(
							|s| match s {
								Selected(key) => [cells.route.set(Entity(key))]
								NoSelection => []
							},
						),
					},
					Ui.options_s(report.map(|r| r.routes.map(|item| { key: item.key, label: item.name }))),
				),
			],
		),
		Ui.text_with("Delivered / ordered pallets  ·  The vertical mark shows available spaces at each depot.", { style: Caption, tone: SecondaryText }),
		Engine.when(cells.breakpoint.signal().map(|bp| bp == Compact), || Ui.text(route.map(|r| "${number(r.delivered)} delivered of ${number(r.demand)} ordered")), || Viz.signals_view({ plan: report.map(Outlook.route_plot), test_id: "routes", reference: "routes", height: Fixed(135), selection: Controlled({ value: selection, on_change: Engine.handle(|pick| [cells.route.set(Entity(Viz.key(pick)))]) }) })),
		Ui.divider({}),
		Ui.status_text(route.map(|r| "${r.lane}    ·    ${number(r.capacity)} spaces    ·    ${number(r.losses)} lost    ·    ${Operations.money(r.profit)} profit"), { text: { numerals: Tabular } }),
	])
}

ledger : () -> Elem(Engine.StoreRoot(_))
ledger = || {
	game = cells.game.signal()
	selected = cells.week.signal()
	result = game.map2(selected, |g, pick| g.history.find_first(|r| r.week.to_str() == Viz.key(pick)) ?? (g.history.last() ?? Harbourline.baseline(g)))
	Engine.when(
		game.map(|g| g.history.is_empty()),
		|| card([Ui.text("Advance a week to start the quarter log.")]),
		|| card([
			Ui.text_with("Closed weeks", { style: Subtitle }),
			Ui.list_view(
				{
					label: "Week results",
					label_visibility: AccessibleOnly,
					columns: [
						{ key: "period", heading: "Week", width: Fixed(72) },
						{ key: "incident", heading: "Incident", width: Fill },
						{ key: "orders", heading: "Ordered", width: Fixed(98), numerals: Tabular },
						{ key: "delivered", heading: "Delivered", width: Fixed(98), numerals: Tabular },
						{ key: "service", heading: "Service", width: Fixed(90), numerals: Tabular },
						{ key: "margin", heading: "Margin", width: Fixed(90), numerals: Tabular },
						{ key: "losses", heading: "Lost", width: Fixed(70), numerals: Tabular },
						{ key: "profit", heading: "Profit", width: Fixed(112), numerals: Tabular },
						{ key: "capital", heading: "Capital", width: Fixed(106), numerals: Tabular },
					],
					visible_rows: 8,
					selected: result.map(|r| Selected(r.week.to_str())),
					on_select: Engine.handle(
						|s| match s {
							Selected(key) => [cells.week.set(Entity(key))]
							NoSelection => []
						},
					),
				},
				game.map(
					|g| g.history.map(
						|r| Ui.list_row(
							{ key: r.week.to_str() },
							[
								Ui.list_cell(r.week.to_str(), {}),
								Ui.list_cell(r.incident, {}),
								Ui.list_cell(number(r.demand), {}),
								Ui.list_cell(number(r.delivered), {}),
								Ui.list_cell(percent(r.service), {}),
								Ui.list_cell(percent(r.margin), {}),
								Ui.list_cell(number(r.losses), {}),
								Ui.list_cell(Operations.money(r.profit), {}),
								Ui.list_cell(Operations.money(r.spend), {}),
							],
						),
					),
				),
			),
			Ui.text_with(result.map(|r| "Week ${r.week.to_str()}   ·   ${r.incident}"), { style: Heading }),
			Ui.text(result.map(|r| r.detail)),
			Ui.text_with(
				result.map(
					|r| {
						project = Harbourline.initiatives.find_first(|p| p.key == r.plan.project).map_ok(|p| p.name) ?? "No purchase"
						"Priority ${r.plan.priority}    ·    Response ${r.plan.response}    ·    ${r.plan.overtime.to_str()} extra shifts    ·    ${project}"
					},
				),
				{ tone: SecondaryText },
			),
			Ui.text(result.map(|r| "Revenue ${Operations.money(r.revenue)}    ·    Operating costs ${Operations.money(r.cost)}    ·    Profit ${Operations.money(r.profit)}    ·    Service risk at close ${percent(r.risk)}")),
		]),
	)
}
