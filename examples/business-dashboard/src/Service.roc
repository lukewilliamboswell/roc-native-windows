import pf.Canvas
import pf.Diagrams
import pf.Format
import pf.Signals as Engine exposing [Elem, Signal]
import pf.SignalsUi as Ui
import pf.System
import pf.Viz
import pf.Worker
import Order

import logic.Harbourline exposing [Report]
import Desk

Service := [].{
	place : Worker.Task(Order.Settings, Order.Drawing, Diagrams.Error)
	place = Worker.task({
		name: "harbourline/dispatch/layout",
		timeout: Ms(15000),
		run!: |settings| {
			graph = Order.workflow(settings.retry)
			requests = graph.nodes.fold([], |acc, node| acc.append({ text: node.label, size: 13.0.F32 }).append({ text: node.detail, size: 11.0.F32 }))
			widths = System.measure_labels!(requests) ? |_| BadMetrics("workflow")
			nodes = graph.nodes.map_with_index(
				|node, i| {
					width = (widths.get(i * 2) ?? 0.0).max(widths.get(i * 2 + 1) ?? 0.0)
					{ ..node, metrics: Measured({ width: width.to_f64() + 8.0, height: 38.0 }) }
				},
			)
			Order.place(settings, { ..graph, nodes })
		},
	})

	cells = Desk.cells.service

	blank : Str -> Viz.Plan
	blank = |title| Viz.Plan.{ title, width: 320, height: 180, marks: [] }

	local_plan : Order.Settings, Report -> Viz.Plan
	local_plan = |settings, report| match settings.page {
		"events" => Order.sequence(settings.retry) ?? blank("Invalid event list")
		"schedule" => Order.timeline(settings.retry) ?? blank("Invalid timeline")
		"regions" => Order.territories(report) ?? blank("Invalid territories")
		_ => blank("Placing services…")
	}

	row_details : Viz.Row, Str -> Str
	row_details = |row, page| match (page, row.cells) {
		("schedule", [owner, start, end, _]) if owner != "Dependency" => {
			start_ms = I64.from_str(start) ?? 0
			end_ms = I64.from_str(end) ?? 0
			time = Format.time_tick(start_ms, Minute, {})
			if (start_ms == end_ms) "${owner} · ${time}" else "${owner} · ${time} – ${Format.time_tick(end_ms, Minute, {})}"
		}
		("regions", [rate, orders, group]) => "${rate} per 100 · ${orders} pallets · Class ${group}"
		_ => Str.join_with(row.cells.drop_if(Str.is_empty), " · ")
	}

	reset : () -> List(Engine.Write(_))
	reset = || [cells.picked.set(Entity("stock")), cells.page.set("owners"), cells.retry.set(Bool.True), cells.compact.set(Bool.False), cells.upstream.set(Bool.True), cells.result.set(Waiting)]

	view : () -> Elem(Engine.StoreRoot(_))
	view = || {
		forecast = Desk.cells.report.signal()
		narrow = Desk.cells.breakpoint.signal().map(|bp| bp == Compact or bp == Medium)
		retry = cells.retry.signal()
		page = cells.page.signal()
		upstream = cells.upstream.signal()
		current = cells.picked.signal()
		key = current.map(Viz.key)
		settings = { retry, page, compact: cells.compact.signal() }.Signal
		request = settings.map(
			|s| match s.page {
				"events" | "schedule" | "regions" => Idle
				_ => Run(s)
			},
		)
		watch = Engine.watch_latest(
			request,
			|req| match req {
				Idle => []
				Run(s) => [place.ask(s)]
			},
			Engine.react(
				|req, answer| match req {
					Idle => []
					Run(s) => [
						cells.result.set(
							match answer {
								Ok(drawing) => Placed({ settings: s, drawing })
								Err(error) => Failed(Str.inspect(error))
							},
						),
					]
				},
			),
		)
		local = { settings, forecast }.Signal.map(|s| local_plan(s.settings, s.forecast))
		focus = { settings, key, upstream }.Signal.map(Order.dependency_keys)
		display = { request, local, focus, result: cells.result.signal() }.Signal.map(
			|state| match (state.request, state.result) {
				(Run(s), Placed(done)) if s == done.settings => Diagrams.drawing(done.drawing, { title: Order.title(s.page), highlight: state.focus })
				(Run(_), Failed(problem)) => blank(problem)
				_ => state.local
			},
		)
		plan = { display, settings }.Signal.map(|state| { ..state.display, revision: Order.revision(state.settings) })
		rows = { plan, page }.Signal.map(
			|state| state.plan.rows.map(
				|row| {
					details = row_details(row, state.page)
					Ui.list_row({ key: row.key }, [Ui.list_cell(row.label, {}), Ui.list_cell(details, { tone: Secondary })])
				},
			),
		)
		status = { plan, key, page }.Signal.map(
			|state| match state.plan.rows.find_first(|row| row.key == state.key) {
				Ok(row) => "${row.label} · ${row_details(row, state.page)}"
				Err(_) => "Select a row to inspect its details"
			},
		)
		selected = { plan, key }.Signal.map(|state| if (state.plan.rows.any(|row| row.key == state.key)) Selected(state.key) else NoSelection)
		linked = |layout, height, table_height| Canvas.with_table(
			{ canvas_ref: "dispatch", table_ref: "steps", canvas_label: "Order workflow", table_label: "Workflow details", height, layout },
			Ui.panel(
				{ surface: Elevated, border: Subtle, width: Fill, padding: 14, radius: 8 },
				Ui.vstack(
					{ spacing: 6, align: Stretch },
					[
						Ui.hstack(
							{ spacing: 14, stack_below: 500, align: Center },
							[
								Ui.text_with(plan.map(|p| p.title), { style: Subtitle }),
								Ui.spacer(),
								Engine.when(
									page.map(|name| name != "regions"),
									|| Ui.badge(retry.map(Order.summary), { tone: retry.map(|on| if (on) Warning else Positive) }),
									|| Ui.empty(),
								),
							],
						),
						Ui.text_with(page.map(Order.note), { style: Caption, tone: SecondaryText }),
						Engine.when(narrow, || Ui.text_with("Select a row below for full details. Widen this window to see the diagram.", { style: BodyStrong }), || Viz.signals_view({ plan, selection: Controlled({ value: current, on_change: Engine.handle(|pick| [cells.picked.set(pick)]) }), height: Fixed(336), reference: "dispatch", test_id: "workflow" })),
					],
				),
			),
			Ui.vstack(
				{ spacing: 12, align: Stretch },
				[
					Ui.status_text(status, { announcement: Polite, text: { style: BodyStrong } }),
					Ui.list_view(
						{
							label: "Details",
							label_visibility: AccessibleOnly,
							columns: [{ key: "stage", heading: "Selection", width: FitContent, min_width: 210, max_width: 260 }, { key: "detail", heading: "Details", width: Fill }],
							selected,
							height: table_height,
							on_select: Engine.handle(
								|choice| [
									cells.picked.set(
										match choice {
											Selected(k) => Entity(k)
											NoSelection => Cleared
										},
									),
								],
							),
						},
						rows,
					),
				],
			),
		)
		Ui.vstack(
			{ spacing: 12, align: Stretch },
			[
				watch,
				Ui.hstack(
					{ spacing: 14, stack_below: 720, align: Center },
					[
						Ui.text_with("Dispatch investigation", { style: Subtitle }),
						Ui.badge(retry.map(|on| if (on) "70 min late" else "50 min early"), { tone: retry.map(|on| if (on) Critical else Positive) }),
						Ui.spacer(),
						Ui.toggle_switch("Recount stock", { checked: retry, on_change: Engine.handle(|on| [cells.retry.set(on)]) }),
					],
				),
				Ui.text_with(forecast.map(|r| "Week ${r.week.to_str()}   /   ${r.incident}   ·   ${r.detail}"), { tone: SecondaryText }),
				Ui.text_with("Case #7184   /   Central Market   /   6 chilled cartons   /   Due by 10:00 UTC", { style: BodyStrong }),
				Ui.hstack(
					{ spacing: 12, stack_below: 820, align: Center },
					[
						Ui.combo_box(
							{
								label: "View",
								selected: page.map(|name| Selected(name)),
								width: Fixed(200),
								on_select: Engine.handle(
									|sel| match sel {
										Selected(name) => [cells.page.set(name)]
										NoSelection => []
									},
								),
							},
							Ui.options([
								{ key: "owners", label: "Team hand-offs" },
								{ key: "dependencies", label: "Dependencies" },
								{ key: "services", label: "Service ownership" },
								{ key: "events", label: "Messages" },
								{ key: "schedule", label: "Timeline" },
								{ key: "regions", label: "Region breakdown" },
								{ key: "network", label: "Service topology" },
							]),
						),
						Ui.spacer(),
						Ui.toggle_switch("Collapse Warehouse", { checked: cells.compact.signal(), enabled: page.map(|name| name == "network"), on_change: Engine.handle(|on| [cells.compact.set(on)]) }),
						Ui.button(upstream.map(|on| if (on) "Trace downstream" else "Trace upstream"), { enabled: request.map(|req| req != Idle), emphasis: Accent, on_press: Engine.handle(|_| [cells.upstream.update(|on| !on)]) }),
					],
				),
				Engine.when(narrow, || linked(Stacked({ spacing: 12 }), Natural, Fixed(236)), || linked(SideBySide({ spacing: 16 }), Fixed(458), Fixed(380))),
				Ui.text_with("The recount replays a single order. Weekly capacity and cost decisions are set in Weekly plan.", { style: Caption, tone: SecondaryText }),
			],
		)
	}
}
