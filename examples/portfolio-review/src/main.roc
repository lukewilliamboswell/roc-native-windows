app [grants, main] { logic: "../logic/main.roc", pf: platform "../../../platform/main.roc" }

import logic.Portfolio
import Review
import pf.Charts
import pf.Engine exposing [Elem]
import pf.Files
import pf.Grants
import pf.Ui
import pf.Viz

main : Engine.Program(_)
main = Engine.program_store({}, |_| store, |_| view())

grants = Grants.use([Grants.files])

initial : { category : Str, report : Str, settings : Portfolio.Settings, revision : U64 }
initial = { category: "committee", report: "priority", settings: { weight: 50, threshold: 60, filter: "all" }, revision: 0 }

initial_pick : Viz.Pick
initial_pick = Entity("routing")

store = Engine.store(
	ReviewDesk,
	{
		model: Engine.cell(initial),
		compact: Engine.cell(Bool.False),
		pick: Engine.cell(initial_pick),
		export: Engine.cell(""),
		status: Engine.cell(""),
	}.Engine.Cells,
)

cells = store.cells()

view : () -> Elem(Engine.StoreRoot(_))
view = || {
	model = cells.model.signal()
	category = model.map(|m| m.category)
	selected = cells.pick.signal()
	plan = model.map(Review.plan)
	saving = Engine.watch_latest(
		cells.export.signal(),
		|svg| if (svg.is_empty()) [] else [Files.save_file({ suggested_name: "portfolio.svg", default_extension: Extension("svg"), filters: [{ label: "SVG", extensions: ["svg"] }], payload: Text(svg) })],
		Engine.react(
			|_, outcome| [
				cells.export.set(""),
				cells.status.set(
					match outcome {
						Ok(Saved({ name, .. })) => "Saved ${name}"
						Ok(Cancelled) => "Export cancelled"
						Err(_) => "Unable to save chart"
					},
				),
			],
		),
	)
	Ui.window(
		{
			title: Engine.const(Title("Portfolio Review")),
			appearance: Engine.const({ scheme: FollowSystem, backdrop: Mica }),
			on_placement_change: Handle(Engine.handle(|place| [cells.compact.set(place.width < 660)])),
			startup: { size: Size({ width: 1210, height: 790 }) },
		},
		Ui.vstack(
			{ spacing: 12, padding: 18, align: Stretch },
			[
				saving,
				Ui.hstack(
					{ align: Center, spacing: 12, stack_below: 620 },
					[
						Ui.text_with("Portfolio Review", { style: Title }),
						Ui.badge("Q2 · Pilot data", { tone: Engine.const(Secondary) }),
						Ui.spacer(),
						Ui.text_with(cells.status.signal(), { style: Caption, tone: SecondaryText }),
						Ui.button(
							"Export SVG",
							{
								emphasis: Accent,
								enabled: plan.map2(cells.export.signal(), |p, pending| !p.rows.is_empty() and pending.is_empty()),
								on_press: Engine.handle_by(
									model,
									|m, _| {
										svg = if m.report == "variance" {
											Charts.Core.emit_svg(Charts.bar_scene({ ..Review.spending, revision: m.revision }), { output_scale: 2 })
										} else {
											Viz.svg(Review.plan(m))
										}
										[cells.export.set(svg), cells.status.set("Choosing save location…")]
									},
								),
							},
						),
					],
				),
				Ui.flex(
					1,
					sections(
						Ui.scroll_view(
							{},
							Ui.vstack(
								{ spacing: 14, align: Stretch, padding: 6 },
								[
									Ui.hstack(
										{ spacing: 16, align: Center, stack_below: 760 },
										[
											Ui.combo_box(
												{
													label: "Review lens",
													width: Fixed(224),
													selected: model.map(|m| Selected(m.report)),
													on_select: Engine.handle_by(
														category,
														|page, choice| match choice {
															NoSelection => []
															Selected(key) => [
																cells.model.update(|s| { ..s, report: key, revision: s.revision + 1 }),
																cells.pick.update(|pick| if (page == "committee" and Portfolio.proposals.any(|p| p.key == Viz.key(pick))) Entity(Viz.key(pick)) else Cleared),
																cells.status.set(""),
															]
														},
													),
												},
												Ui.options_s(category.map(Review.reports)),
											),
											Ui.flex(
												1,
												Ui.text_with(
													model.map(
														|m| match m.category {
															"committee" => Review.summary(m.settings)
															"budget" => "$2.03m requested across three workstreams"
															"customers" => "3,100 of 12,000 invited households received a delivery"
															"delivery" if m.report == "panels" => "1,420 locker pickups across two depots"
															"delivery" => "Compare the pilot with previous delivery times"
															_ => "3,100 parcels moved through two depots"
														},
													),
													{ style: Subtitle },
												),
											),
										],
									),
									Engine.when(category.map(|page| page == "committee"), || controls(), || Ui.empty()),
									Ui.hstack(
										{ spacing: 14, align: Stretch, stack_below: 970 },
										[
											Ui.flex(
												3,
												Ui.panel(
													{ surface: Elevated, border: Subtle, radius: 8, padding: 14, width: Fill },
													Ui.vstack(
														{ align: Stretch, spacing: 8 },
														[
															Ui.text_with(plan.map(|p| p.title), { style: Heading }),
															Engine.when(
																model.map(|m| m.report == "variance"),
																|| Charts.bar_chart({
																	categories: Engine.const(Review.spending.categories),
																	category_keys: Engine.const(Review.spending.category_keys),
																	highlight: Highlight(selected),
																	series: Engine.const(Review.spending.series),
																	orientation: Review.spending.orientation,
																	height: Fixed(308),
																	description: Described({ label: Engine.const(Review.spending.title) }),
																	behavior: {
																		test_id: "funding",
																		revision: model.map(|m| m.revision),
																		on_select_mark: Handle(
																			Engine.handle(
																				|result| match result {
																					Ok(pick) => [cells.pick.set(pick)]
																					Err(_) => []
																				},
																			),
																		),
																	},
																}),
																|| Viz.view({
																	plan,
																	height: Fixed(308),
																	test_id: "exhibit",
																	reference: "review",
																	selection: Controlled({ value: selected, on_change: Engine.handle(|pick| [cells.pick.set(pick)]) }),
																}),
															),
															Ui.text_with(plan.map(|p| p.description), { tone: SecondaryText, style: Caption }),
														],
													),
												),
											),
											Ui.flex(
												2,
												Ui.panel(
													{ surface: Elevated, border: Subtle, radius: 8, padding: 14, width: Fill },
													Ui.vstack(
														{ align: Stretch, spacing: 8 },
														[
															Ui.text_with("Underlying figures", { style: Heading }),
															Ui.text_with(plan.map(|p| Str.join_with(p.columns, "   /   ")), { style: Caption, tone: SecondaryText }),
															Ui.list_view(
																{
																	label: "Visible figures",
																	label_visibility: AccessibleOnly,
																	columns: [{ key: "name", heading: "Item", width: Fixed(140) }, { key: "values", heading: "Values", width: Fill, numerals: Tabular }],
																	visible_rows: 8,
																	selected: selected.map(|pick| if (pick == Cleared) NoSelection else Selected(Viz.key(pick))),
																	on_select: Engine.handle(
																		|choice| match choice {
																			Selected(key) => [cells.pick.set(Entity(key))]
																			NoSelection => [cells.pick.set(Cleared)]
																		},
																	),
																},
																plan.map(|p| p.rows.map(|r| Ui.list_row({ key: r.key }, [Ui.list_cell(r.label, {}), Ui.list_cell(Str.join_with(r.cells, "   /   "), {})]))),
															),
														],
													),
												),
											),
										],
									),
									Ui.panel(
										{ surface: Inset, radius: 8, padding: 12, width: Fill },
										Ui.vstack(
											{ spacing: 6, align: Stretch },
											[
												Ui.text_with(plan.map2(selected, Review.row_detail), { style: BodyStrong, numerals: Tabular }),
												Engine.when(category.map(|page| page == "committee"), || Ui.text_with(selected.map(|s| Portfolio.proposals.find_first(|p| p.key == Viz.key(s)).map_ok(|project| "${project.owner} · ${project.action}") ?? "Pick a proposal to see the next step."), { tone: SecondaryText }), || Ui.empty()),
											],
										),
									),
								],
							),
						),
					),
				),
			],
		),
	)
}

sections : Elem(Engine.StoreRoot(_)) -> Elem(Engine.StoreRoot(_))
sections = |page| {
	category = cells.model.signal().map(|m| m.category)
	choices : List(Ui.Choice)
	choices = [
		{ key: "committee", label: "Priorities" },
		{ key: "budget", label: "Investment" },
		{ key: "customers", label: "Customer demand" },
		{ key: "delivery", label: "Pilot outcomes" },
		{ key: "network", label: "Network" },
	]
	switch_page = |key| [
		cells.model.update(|s| { ..s, category: key, report: Review.first_report(key), revision: s.revision + 1 }),
		cells.pick.set(Cleared),
		cells.status.set(""),
	]
	Engine.when(
		cells.compact.signal(),
		|| Ui.vstack(
			{ align: Stretch, spacing: 8 },
			[
				Ui.combo_box(
					{
						label: "Review sections",
						selected: category.map(|key| Selected(key)),
						width: Fill,
						on_select: Engine.handle(
							|choice| match choice {
								Selected(key) => switch_page(key)
								NoSelection => []
							},
						),
					},
					Ui.options(choices),
				),
				Ui.flex(1, page),
			],
		),
		|| Ui.tabs({ label: "Review sections", label_visibility: AccessibleOnly, selected: category, on_select: Engine.handle(switch_page) }, choices.map(|choice| Ui.tab(choice.key, Engine.const(choice.label))), page),
	)
}

controls : () -> Elem(Engine.StoreRoot(_))
controls = || {
	settings = cells.model.signal().map(|m| m.settings)
	Ui.hstack(
		{ spacing: 18, align: Center, stack_below: 820 },
		[
			Ui.combo_box(
				{
					label: "Quadrant",
					selected: settings.map(|s| Selected(s.filter)),
					width: Fixed(180),
					on_select: Engine.handle(
						|choice| match choice {
							NoSelection => []
							Selected(filter) => [cells.model.update(|m| { ..m, settings: { ..m.settings, filter }, revision: m.revision + 1 })]
						},
					),
				},
				Ui.options([
					{ key: "all", label: "All proposals" },
					{ key: "now", label: "Ready to invest" },
					{ key: "prepare", label: "Prepare first" },
					{ key: "quick", label: "Quick wins" },
					{ key: "wait", label: "Defer" },
				]),
			),
			Ui.flex(
				1,
				Ui.vstack(
					{ align: Stretch, spacing: 4 },
					[
						Ui.text_with(settings.map(|s| "Impact ${s.weight.to_str()}%  /  Readiness ${(100 - s.weight).to_str()}%"), { style: BodyStrong }),
						Ui.slider(settings.map(|s| s.weight), { label: "Impact weight", step: 5, on_change: Engine.handle(|weight| [cells.model.update(|m| { ..m, settings: { ..m.settings, weight }, revision: m.revision + 1 })]) }),
					],
				),
			),
			Ui.flex(
				1,
				Ui.vstack(
					{ align: Stretch, spacing: 4 },
					[
						Ui.text_with(settings.map(|s| "Threshold ${s.threshold.to_str()}/100"), { style: BodyStrong }),
						Ui.slider(settings.map(|s| s.threshold), { label: "Quadrant threshold", step: 5, on_change: Engine.handle(|threshold| [cells.model.update(|m| { ..m, settings: { ..m.settings, threshold }, revision: m.revision + 1 })]) }),
					],
				),
			),
			Ui.button("Reset", { on_press: Engine.handle(|_| [cells.model.update(|m| { ..initial, revision: m.revision + 1 }), cells.pick.set(initial_pick), cells.status.set("")]) }),
		],
	)
}

## A ready proposal remains selected by business ID through a rank reversal.
expect {
	current = Review.plan(initial)
	revised = Review.plan({ ..initial, settings: { ..initial.settings, weight: 90 }, revision: 1 })
	current.rows.first().map_ok(|r| r.key) == Ok("routing") and revised.rows.first().map_ok(|r| r.key) == Ok("lockers") and Review.row_detail(revised, initial_pick).contains("Route planner")
}

## Every report exposes its backing rows and a deterministic standalone graphic.
expect {
	Review.categories.all(
		|category| Review.reports(category).all(
			|topic| {
				p = Review.plan({ ..initial, category, report: topic.key })
				warnings = Viz.layout(p).issues
				warnings.is_empty() and !p.marks.is_empty() and !p.rows.is_empty() and p.rows.all(|r| r.cells.len() == p.columns.len()) and Viz.svg(p).contains("<svg")
			},
		),
	)
}
