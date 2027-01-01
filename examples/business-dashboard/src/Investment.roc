import logic.Harbourline
import Analytics
import Desk
import pf.Charts
import pf.Files
import pf.Format
import pf.Signals as Engine exposing [Elem, Signal]
import pf.SignalsUi as Ui
import pf.Viz

cells = Desk.cells

Investment := [].{
	save : () -> Elem(Engine.StoreRoot(_))
	save = || Engine.watch_latest(
		cells.export.signal(),
		|svg| if (svg.is_empty()) [] else [Files.save_file({ suggested_name: "harbourline.svg", default_extension: Extension("svg"), filters: [{ label: "SVG", extensions: ["svg"] }], payload: Text(svg) })],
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

	view : () -> Elem(Engine.StoreRoot(_))
	view = || {
		model = cells.model.signal()
		category = model.map(|m| m.category)
		selected = cells.pick.signal()
		plan = model.map(Analytics.plan)
		choices : List(Ui.Choice)
		choices = [
			{ key: "committee", label: "Priorities" },
			{ key: "budget", label: "Funding" },
			{ key: "customers", label: "Customer demand" },
			{ key: "delivery", label: "Pilot outcomes" },
			{ key: "network", label: "Network" },
		]
		switch_page = |key| [
			cells.model.update(|s| { ..s, category: key, report: Analytics.first_report(key), revision: s.revision + 1 }),
			cells.pick.set(Cleared),
			cells.status.set(""),
		]

		Ui.vstack(
			{ align: Stretch, spacing: 12 },
			[
				Ui.hstack(
					{ align: Center, stack_below: 940, spacing: 12 },
					[
						Ui.combo_box(
							{
								label: "Evidence",
								width: Fixed(176),
								selected: category.map(|key| Selected(key)),
								on_select: Engine.handle(
									|choice| match choice {
										Selected(key) => switch_page(key)
										NoSelection => []
									},
								),
							},
							Ui.options(choices),
						),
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
											cells.pick.update(|pick| if (page == "committee" and Harbourline.initiatives.any(|p| p.key == Viz.key(pick))) Entity(Viz.key(pick)) else Cleared),
											cells.status.set(""),
										]
									},
								),
							},
							Ui.options_s(category.map(Analytics.reports)),
						),
						Ui.flex(
							1,
							Ui.vstack(
								{ spacing: 2, align: Stretch },
								[
									Ui.text_with(
										model.map(
											|m| match m.category {
												"committee" => Analytics.summary(m.settings)
												"budget" => "$205,000 requested against a $120,000 capital budget"
												"customers" => "Pilot quarter · 3,100 first deliveries to 12,000 invited accounts"
												"delivery" => "Pilot quarter · Compare travel times and service reliability"
												_ => "Pilot quarter · Follow 3,100 pallets through two depots"
											},
										),
										{ style: Heading },
									),
									Ui.status_text(cells.status.signal(), { text: { style: Caption, tone: SecondaryText } }),
								],
							),
						),
						Ui.button(
							"Export SVG",
							{
								emphasis: Accent,
								enabled: plan.map2(cells.export.signal(), |p, pending| !p.rows.is_empty() and pending.is_empty()),
								on_press: Engine.handle_by(
									model,
									|m, _| {
										svg = if m.report == "variance" {
											Charts.Core.emit_svg(Charts.bar_scene({ ..Analytics.spending, revision: m.revision }), { output_scale: 2 })
										} else {
											Viz.svg(Analytics.plan(m))
										}
										[cells.export.set(svg), cells.status.set("Choosing save location…")]
									},
								),
							},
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
												categories: Engine.const(Analytics.spending.categories),
												category_keys: Engine.const(Analytics.spending.category_keys),
												highlight: Highlight(selected),
												series: Engine.const(Analytics.spending.series),
												orientation: Analytics.spending.orientation,
												height: Fixed(300),
												description: Described({ label: Engine.const(Analytics.spending.title) }),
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
											|| Viz.signals_view({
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
												columns: [{ key: "name", heading: "Item", width: FitContent, min_width: 185, max_width: 240 }, { key: "values", heading: "Values", width: Fill, numerals: Tabular }],
												visible_rows: 7,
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
					{ surface: Elevated, border: Subtle, radius: 8, padding: 14, width: Fill },
					Ui.vstack(
						{ spacing: 8, align: Stretch },
						[
							Ui.text_with(plan.map2(selected, Analytics.row_detail), { style: BodyStrong, numerals: Tabular }),
							Engine.when(category.map(|page| page == "committee"), || proposal(), || Ui.empty()),
						],
					),
				),
			],
		)
	}
}

proposal : () -> Elem(Engine.StoreRoot(_))
proposal = || {
	choice = { game: cells.game.signal(), plan: cells.plan.signal(), key: cells.pick.signal().map(Viz.key), settings: cells.model.signal().map(|m| m.settings) }.Signal.map(|s| { game: s.game, plan: s.plan, item: Harbourline.ranked(s.settings).find_first(|p| p.key == s.key) })
	Ui.hstack(
		{ align: Center, stack_below: 800, spacing: 12 },
		[
			Ui.flex(
				1,
				Ui.text(
					choice.map(
						|s| match s.item {
							Err(_) => "Select a proposal to review its cost and effect."
							Ok(p) => {
								amount = Format.currency(p.cost.to_f64(), { decimals: 0 })
								state = if (s.game.funded.contains(p.key)) "Funded" else if (s.plan.project == p.key) "In weekly plan" else if (s.game.budget < p.cost) "Over budget" else "Available"
								"${p.owner} · ${amount} · ${state}    ${p.effect}"
							}
						},
					),
				),
			),
			Ui.button(
				"Add to weekly plan",
				{
					enabled: choice.map(
						|s| match s.item {
							Err(_) => Bool.False
							Ok(p) => !s.game.finished and !s.game.funded.contains(p.key) and s.game.budget >= p.cost and s.plan.project != p.key
						},
					),
					emphasis: Accent,
					on_press: Engine.handle_by(
						choice,
						|s, _| match s.item {
							Err(_) => []
							Ok(p) => Desk.plan_writes(s.game, { ..s.plan, project: p.key }).append(cells.section.set("overview"))
						},
					),
				},
			),
		],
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
			Ui.button("Reset weights", { on_press: Engine.handle(|_| [cells.model.update(|m| { ..Analytics.initial, revision: m.revision + 1 }), cells.pick.set(Entity("routing")), cells.status.set("")]) }),
		],
	)
}
