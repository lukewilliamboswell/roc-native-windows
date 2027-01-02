import logic.Ledger
import pf.Canvas
import pf.Files
import pf.Reports
import pf.Signals as Engine exposing [Elem, Signal]
import pf.SignalsUi as Ui
import pf.Viz
import Review
import PrintReview
import Spreadsheet
import Word

import Panels
import Desk

Exports := [].{
	initial = Panels.initial

	Export : [CSV, Excel, Diagram, Word, PDF, SVG]

	cells = Desk.cells.finance

	document : Review.Frozen, Export -> Try(Panels.Document, _)
	document = |frozen, kind| {
		snapshot = frozen.snapshot()
		match kind {
			CSV => Ok({ extension: "csv", bytes: Reports.csv(snapshot).to_utf8() })
			Excel => Ok({ extension: "xlsx", bytes: Spreadsheet.workbook(snapshot) ? SpreadsheetFailed })
			Diagram => Ok({ extension: "xlsx", bytes: Spreadsheet.diagram(snapshot) ? SpreadsheetFailed })
			Word => Ok({ extension: "docx", bytes: Word.document(snapshot) ? WordFailed })
			PDF => Ok({ extension: "pdf", bytes: PrintReview.pdf(snapshot) ? PdfFailed })
			SVG => Ok({ extension: "svg", bytes: Viz.svg(frozen.chart()).to_utf8() })
		}
	}

	## Start capture only from the frozen comparison. A tab switch, resize
	## to compact or replacement freeze invalidates the outstanding request.
	preview : () -> Elem(Engine.StoreRoot(_))
	preview = || {
		frozen : Signal(_, Panels.Snapshot)
		frozen = cells.frozen.signal()
		Engine.when(
			frozen.map(
				|s| match s {
					Draft => Bool.False
					Frozen(_) => Bool.True
				},
			),
			|| Ui.vstack(
				{ align: Stretch, spacing: 4 },
				[
					Ui.button(
						"Save Excel preview",
						{
							enabled: cells.capture.signal().map(
								|s| match s {
									Draft => Bool.True
									Frozen(_) => Bool.False
								},
							),
							on_press: Engine.handle_by(frozen, |item, _| [cells.capture.set(item)]),
						},
					),
					Viz.signals_view({
						plan: frozen.map(
							|s| match s {
								Frozen(item) => item.chart()
								Draft => Viz.Plan.{ title: "Unavailable", width: 600, height: 250, marks: [] }
							},
						),
						reference: "frozen-comparison",
						height: Fixed(230),
					}),
				],
			),
			|| Ui.text("Freeze the current rows before saving a preview."),
		)
	}

	capture : () -> Elem(Engine.StoreRoot(_))
	capture = || {
		current = { frozen: cells.frozen.signal(), tab: cells.section.signal(), size: Desk.cells.breakpoint.signal() }.Signal
		Engine.watch(
			cells.capture.signal(),
			|request| match request {
				Draft => []
				Frozen(_) => [Canvas.export_png({ reference: "frozen-comparison", scale: 2.0 })]
			},
			Engine.react_by(
				current,
				|state, request, result| {
					finish = cells.capture.set(Draft)
					match (request, state.frozen, result) {
						(Frozen(item), Frozen(mounted), Ok(png)) if state.tab == "frozen" and state.size != Compact => {
							match Spreadsheet.preview(item, mounted, png) {
								Ok(bytes) => [finish, cells.destination.set(Write({ extension: "xlsx", bytes }))]
								Err(StalePreview) => [finish, cells.status.set("The frozen comparison changed. Review it before saving again.")]
								Err(InvalidPlan) => [finish, cells.status.set("Resolve the comparison errors before saving a preview.")]
								Err(Workbook(_)) => [finish, cells.status.set("Excel could not include the preview. Check the image and values.")]
							}
						}
						_ => [finish, cells.status.set("Open the frozen comparison and try saving the preview again.")]
					}
				},
			),
		)
	}

	save : () -> Elem(Engine.StoreRoot(_))
	save = || Engine.watch(
		cells.destination.signal(),
		|request| match request {
			Idle => []
			Write(file) => [
				Files.save_file({
					suggested_name: "harbourline.${file.extension}",
					default_extension: Extension(file.extension),
					filters: [{ label: "Harbourline finance", extensions: [file.extension] }],
					payload: Bytes(file.bytes),
				}),
			]
		},
		Engine.react(
			|_, result| [
				cells.destination.set(Idle),
				cells.status.set(
					match result {
						Ok(Saved({ name, .. })) => "Saved ${name}"
						Ok(Cancelled) => "Export cancelled."
						Err(error) => "Could not save. ${Str.inspect(error)}"
					},
				),
			],
		),
	)

	export_button : Str, Export -> Elem(Engine.StoreRoot(_))
	export_button = |label, kind| {
		frozen : Signal(_, Panels.Snapshot)
		frozen = cells.frozen.signal()
		Ui.button(
			Engine.const(label),
			{
				enabled: frozen.map(
					|state| match state {
						Draft => Bool.False
						Frozen(_) => Bool.True
					},
				),
				on_press: Engine.handle_by(
					frozen,
					|state, _| match state {
						Draft => []
						Frozen(item) => match document(item, kind) {
							Ok(doc) => [cells.destination.set(Write(doc))]
							Err(SpreadsheetFailed(_)) => [cells.status.set("Excel could not preserve these values and drawing. Check column units and precision.")]
							Err(WordFailed(_)) => [cells.status.set("Word could not fit the report. Check the table width and text.")]
							Err(PdfFailed(_)) => [cells.status.set("PDF generation failed. Check the text and available fonts.")]
						}
					},
				),
			},
		)
	}

	exports : Signal(Engine.StoreRoot(_), Ledger.Review) -> Elem(Engine.StoreRoot(_))
	exports = |state| {
		pick = cells.selection.signal()
		inputs = { state, pick, subset: cells.subset.signal() }.Signal
		frozen : Signal(_, Panels.Snapshot)
		frozen = cells.frozen.signal()
		Ui.vstack(
			{ spacing: 8, align: Stretch },
			[
				Ui.hstack(
					{ spacing: 12, align: Center, stack_below: 650 },
					[
						Ui.checkbox("Selected driver only", { checked: cells.subset.signal(), on_change: Engine.handle(|v| [cells.subset.set(v)]) }),
						Ui.button(
							"Freeze for export",
							{
								emphasis: Accent,
								enabled: inputs.map(|s| s.state.scenario.source != BadTotal and (!s.subset or s.state.rows.any(|r| r.key == Viz.key(s.pick)))),
								on_press: Engine.handle_by(
									inputs,
									|s, _| {
										filter = if (s.subset) Only(Viz.key(s.pick)) else All
										match Review.freeze(s.state, filter) {
											Ok(item) => [cells.frozen.set(Frozen(item)), cells.status.set("Snapshot ready. Changes to the ledger will leave this export unchanged.")]
											Err(error) => [cells.status.set("Cannot freeze. ${Str.inspect(error)}")]
										}
									},
								),
							},
						),
						Ui.text_with(
							frozen.map(
								|s| match s {
									Draft => "Freeze the current rows before exporting."
									Frozen(item) => item.caption()
								},
							),
							{ tone: SecondaryText },
						),
					],
				),
				Ui.hstack(
					{ spacing: 8, align: Center, stack_below: 680 },
					[
						export_button("Excel chart", Excel),
						export_button("Excel diagram", Diagram),
						export_button("Word brief", Word),
						export_button("PDF", PDF),
						export_button("CSV", CSV),
						export_button("Comparison SVG", SVG),
					],
				),
			],
		)
	}

	controls : () -> Elem(Engine.StoreRoot(_))
	controls = || {
		scenario = cells.scenario.signal()
		Ui.hstack(
			{ align: Center, spacing: 18, stack_below: 750 },
			[
				Ui.flex(
					1,
					Ui.combo_box(
						{
							label: "Dataset",
							label_visibility: AccessibleOnly,
							selected: scenario.map(
								|s| Selected(
									match s.source {
										Posted => "posted"
										MissingFreight => "missing"
										BadTotal => "bad"
									},
								),
							),
							on_select: Engine.handle(
								|choice| [
									cells.scenario.update(
										|s| {
											..s,
											revision: s.revision + 1,
											source: match choice {
												Selected("missing") => MissingFreight
												Selected("bad") => BadTotal
												_ => Posted
											},
										},
									),
								],
							),
						},
						Ui.options([{ key: "posted", label: "Weekly ledger" }, { key: "missing", label: "Missing invoice" }, { key: "bad", label: "Unbalanced close" }]),
					),
				),
				Ui.flex(
					2,
					Ui.slider(
						scenario.map(|s| s.recovery),
						{
							label: "Freight recovery",
							range: { min: 0, max: 15 },
							on_change: Engine.handle(|v| [cells.scenario.update(|s| { ..s, recovery: v, revision: s.revision + 1 })]),
						},
					),
				),
				Ui.text_with(scenario.map(|s| "${Ledger.money(s.recovery.to_i64() * 100)} recovered"), { style: BodyStrong, numerals: Tabular }),
				Ui.checkbox(
					"Largest impact first",
					{
						checked: scenario.map(|s| s.order == ImpactOrder),
						on_change: Engine.handle(|enabled| [cells.scenario.update(|s| { ..s, order: if (enabled) ImpactOrder else LedgerOrder, revision: s.revision + 1 })]),
					},
				),
				Ui.button(
					"Reset",
					{
						on_press: Engine.handle(
							|_| [
								cells.scenario.update(|s| Ledger.Scenario.{ revision: s.revision + 1 }),
								cells.selection.set(initial),
								cells.subset.set(Bool.False),
								cells.status.set("Ledger reset. Any frozen export is unchanged."),
							],
						),
					},
				),
			],
		)
	}

	chart : Str, Signal(Engine.StoreRoot(_), Viz.Plan) -> Elem(Engine.StoreRoot(_))
	chart = |test_id, plan| Viz.signals_view({
		plan,
		test_id,
		reference: test_id,
		height: Fixed(274),
		selection: Controlled({ value: cells.selection.signal(), on_change: Engine.handle(|pick| [cells.selection.set(pick)]) }),
	})

	card : Elem(ctx) -> Elem(ctx)
	card = |child| Ui.panel({ surface: Elevated, border: Subtle, padding: 14, radius: 8, width: Fill }, child)

	ledger : Signal(Engine.StoreRoot(_), Ledger.Review) -> Elem(Engine.StoreRoot(_))
	ledger = |state| {
		headings = ["Driver", "Plan", "Forecast", "Profit impact"].map(|label| Ui.text_with(Engine.const(label), { style: BodyStrong }))
		cell = |text| Ui.vstack({ justify: Center }, [Ui.text_with(text, { numerals: Tabular })])
		rows = [0, 1, 2, 3].map(
			|i| {
				row = state.map(|s| s.rows.get(i) ?? crash "ledger: missing built-in row")
				Ui.grid(
					{ columns: FixedColumns(4) },
					[
						Ui.button(row.map(|r| r.label), { on_press: Engine.handle_by(row, |r, _| [cells.selection.set(Entity(r.key))]) }),
						cell(row.map(|r| Ledger.money(r.plan))),
						cell(row.map(|r| Ledger.display(r.forecast))),
						cell(row.map(|r| Ledger.display(Ledger.impact(r)))),
					],
				)
			},
		)
		Ui.vstack({ align: Stretch, spacing: 14 }, [Ui.grid({ columns: FixedColumns(4) }, headings)].concat(rows))
	}

	graphics : Signal(Engine.StoreRoot(_), Ledger.Review) -> Elem(Engine.StoreRoot(_))
	graphics = |state| {
		section = cells.section.signal()
		issue = state.map(Review.message)
		Ui.grid(
			{ columns: FixedColumns(2) },
			[
				card(
					Ui.vstack(
						{ align: Stretch },
						[
							Ui.text_with("Profit drivers", { style: Subtitle }),
							chart("drivers", state.map(Review.tree)),
						],
					),
				),
				card(
					Ui.tabs(
						{ label: "Comparison", label_visibility: AccessibleOnly, selected: section, on_select: Engine.handle(|key| [cells.section.set(key)]) },
						[Ui.tab("pairs", "Plan vs forecast"), Ui.tab("bridge", "Profit bridge"), Ui.tab("table", "Ledger"), Ui.tab("frozen", "Frozen")],
						Engine.switch(
							section,
							["pairs", "bridge", "table", "frozen"],
							|key| match key {
								"table" => ledger(state)
								"frozen" => preview()
								"bridge" => Engine.when(
									issue.map(Str.is_empty),
									|| chart("profit-bridge", state.map(|s| Review.bridge(s) ?? Viz.Plan.{ title: "Unavailable", width: 600, height: 250, marks: [] })),
									|| Ui.text("Resolve the reconciliation issue to see the profit bridge."),
								)
								_ => chart("comparison", state.map(Review.comparison))
							},
						),
					),
				),
			],
		)
	}

	## Replace the canvas and four-column table with one line per metric.
	compact : Signal(Engine.StoreRoot(_), Ledger.Review) -> Elem(Engine.StoreRoot(_))
	compact = |state| {
		rows = [0, 1, 2, 3].map(
			|i| {
				row = state.map(|s| s.rows.get(i) ?? crash "ledger: missing built-in row")
				Ui.vstack(
					{ align: Stretch, spacing: 3 },
					[
						Ui.button(row.map(|r| r.label), { on_press: Engine.handle_by(row, |r, _| [cells.selection.set(Entity(r.key))]) }),
						Ui.text(row.map(|r| "Plan ${Ledger.money(r.plan)}  ·  Forecast ${Ledger.display(r.forecast)}")),
						Ui.text_with(row.map(|r| "Signed impact ${Ledger.display(Ledger.impact(r))}"), { tone: SecondaryText }),
					],
				)
			},
		)
		card(Ui.vstack({ align: Stretch, spacing: 10 }, [Ui.text_with("Driver ledger", { style: Subtitle }), Ui.text("Select a driver to see the source. Widen the window to compare charts.")].concat(rows)))
	}

	reset : () -> List(Engine.Write(_))
	reset = || [cells.scenario.set(Ledger.Scenario.{}), cells.selection.set(initial), cells.section.set("pairs"), cells.subset.set(Bool.False), cells.frozen.set(Draft), cells.capture.set(Draft), cells.destination.set(Idle), cells.status.set("Select a driver to inspect its effect on profit.")]

	view : () -> Elem(Engine.StoreRoot(_))
	view = || {
		game = Desk.cells.game.signal()
		plan = Desk.cells.report.signal()
		state = { game, plan, scenario: cells.scenario.signal() }.Signal.map(|s| Ledger.for_week(s.game, s.plan, s.scenario))
		info = { state, pick: cells.selection.signal() }.Signal.map(|s| Review.evidence(s.state, Viz.key(s.pick)))
		issue = state.map(Review.message)
		Ui.vstack(
			{ spacing: 12, align: Stretch },
			[
				save(),
				capture(),
				Ui.hstack(
					{ align: Center, spacing: 12, stack_below: 730 },
					[
						Ui.text_with("Weekly ledger", { style: Subtitle }),
						Ui.badge(state.map(|s| "Week ${s.week.to_str()} · USD"), { tone: Engine.const(Secondary) }),
						Ui.spacer(),
						Ui.text_with(
							state.map(
								|s| match s.profit {
									Known(n) => "Forecast profit ${Ledger.money(n)}  ·  ${Ledger.money(n - s.baseline)} vs plan"
									NotReceived => "Forecast unavailable"
								},
							),
							{ style: Subtitle, numerals: Tabular },
						),
					],
				),
				controls(),
				Engine.when(
					issue.map(|message| !message.is_empty()),
					|| Ui.info_bar({ severity: Engine.const(Warning), title: "Reconciliation", message: issue }),
					|| Ui.text_with("Plan assumes no intervention this week. Freight credits are a what-if adjustment to this report only.", { tone: SecondaryText }),
				),
				Engine.when(Desk.cells.breakpoint.signal().map(|bp| bp == Compact), || compact(state), || graphics(state)),
				Ui.expander(
					{ title: Engine.const("Source and calculation"), expanded: cells.calculation.signal(), on_toggle: Engine.handle(|v| [cells.calculation.set(v)]) },
					Ui.vstack(
						{ spacing: 4, align: Stretch },
						[
							Ui.hstack(
								{ spacing: 16, align: Center, stack_below: 600 },
								[
									Ui.text_with(info.map(|i| i.heading), { style: Subtitle }),
									Ui.text_with(info.map(|i| i.amount), { numerals: Tabular }),
									Ui.spacer(),
									Ui.text_with(info.map(|i| i.impact), { style: BodyStrong, numerals: Tabular }),
								],
							),
							Ui.text_with(info.map(|i| i.source), { tone: SecondaryText }),
						],
					),
				),
				exports(state),
				Ui.status_text(cells.status.signal(), { announcement: Polite }),
			],
		)
	}
}
