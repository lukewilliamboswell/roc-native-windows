app [grants, main] { pf: platform "../../../platform/main.roc" }

import Stock
import StockStyle
import pf.Dashboard
import pf.Engine exposing [Elem, Signal]
import pf.Files
import pf.Grants
import pf.Ui
import pf.Worker

main : Engine.Program(_)
main = Engine.program_store({}, |_| store, |_| view()).with_workers([reconcile.registration(), export_counts.registration()])

grants = Grants.use([Grants.direct3d, Grants.workers])

reconcile : Worker.Task(List(Stock.Count), Stock.Summary, Worker.Never)
reconcile = Worker.task({
	name: "roc-native-windows.example/workers/reconcile",
	run!: |counts| Ok(Stock.reconcile(counts)),
})

## Write the submitted counts to a CSV file in the job. Each builder
## operation answers only the refusals it can meet, and `?` gathers them
## into `Files.BuildError`.
export_counts : Worker.Task(List(Stock.Count), Engine.File, Files.BuildError)
export_counts = Worker.task({
	name: "roc-native-windows.example/workers/export",
	run!: |counts| {
		csv = Files.build!({ name: "stock-counts.csv", mime: Mime("text/csv") })?
		csv.append!("expected,counted\r\n".to_utf8())?
		for count in counts {
			csv.append!("${count.expected.to_str()},${count.counted.to_str()}\r\n".to_utf8())?
		}
		csv.finish!()
	},
})

## What the page says about an export that did not produce a file.
export_failed : Worker.Error(Files.BuildError) -> Str
export_failed = |error| match error {
	Failed(TooLarge({ limit, size, adding })) => "The export would pass ${limit.to_str()} bytes: it holds ${size.to_str()} and needs ${adding.to_str()} more."
	Failed(Unreadable) => "A file the export copies changed or went away."
	Failed(TooManyHandles({ limit })) => "The export job already holds ${limit.to_str()} files."
	Failed(Unwritable(DiskFull)) => "The disk is full."
	Failed(Unwritable(AccessDenied)) => "The temporary folder refused the export."
	Failed(Unwritable(Other(code))) => "The export could not be written (Windows error ${code.to_str()})."
	other => "Export failed: ${Str.inspect(other)}"
}

inventory =
	match Engine.Table.from_list([
		{ key: 1.U64, row: Stock.new("Paper", 4) },
		{ key: 2.U64, row: Stock.new("Labels", 8) },
		{ key: 3.U64, row: Stock.new("Folders", 3) },
		{ key: 4.U64, row: Stock.new("Notebooks", 12) },
	]) {
		Ok(table) => table
		Err(DuplicateKey(key)) => crash "Duplicate inventory key: ${key.to_str()}"
	}

Query : { reverse : Bool, mismatches : Bool }

Job : { serial : U64, running : Bool, counts : List(Stock.Count) }

initial_job : Job
initial_job = { serial: 0, running: Bool.False, counts: [] }

Variance : [NoSnapshot, Measured({ total : U64, different : U64 })]

store = Engine.store(
	Inventory,
	{
		counts: Engine.table(inventory),
		grid: Engine.cell(Ui.GridController.init({ target: "stock-grid" })),
		reverse: Engine.cell(Bool.False),
		mismatches: Engine.cell(Bool.False),
		second_page: Engine.cell(Bool.False),
		job: Engine.cell(initial_job),
		export: Engine.cell(initial_job),
		variance: Engine.cell(NoSnapshot),
		status: Engine.cell("Edit a count, then reconcile a snapshot."),
	}.Engine.Cells,
)

cells = store.cells()

plan : Query -> Engine.QueryPlan(U64, Stock.Item, (U64, U64))
plan = |query| Engine.sort_by({
	keep: |_, item| keep_item(query, item),
	sort: |key, _| rank(query, key),
})

keep_item : Query, Stock.Item -> Bool
keep_item = |query, item| !query.mismatches or item.counted != item.expected

rank : Query, U64 -> U64
rank = |query, key| if (query.reverse) 4 - key else key

paste_error : Ui.GridPasteError -> Str
paste_error = |problem| match problem {
	Unavailable => "The clipboard does not contain readable text."
	Malformed => "Paste a rectangular set of tab-separated values."
	TooLarge => "The paste is too large."
	OutsideGrid => "The paste does not fit the mounted grid."
	SelectionMismatch => "The pasted cells must match the selected rectangle."
	ReadOnlyCell => "The paste includes a read-only cell."
}

paste_updates = |table, query, page, batch| {
	ordered = table.to_list().keep_if(|entry| keep_item(query, entry.row)).sort_with(
		|left, right| {
			a = rank(query, left.key)
			b = rank(query, right.key)
			if (a < b) Before else if (a > b) After else Same
		},
	)
	visible = ordered.drop_first(if (page) 3 else 0).take_first(3)
	replacements = Stock.paste(visible, batch)?
	Ok(replacements.fold(table, |next, change| next.update(change.key, |_| change.row)))
}

view : () -> Elem(Engine.StoreRoot(_))
view = || {
	design = StockStyle.{}
	query = { reverse: cells.reverse.signal(), mismatches: cells.mismatches.signal() }.Signal.map(|value| value)
	page = cells.second_page.signal()
	window = page.map(|second| { start: if (second) 3 else 0, count: 3 })
	job = cells.job.signal()
	export_job = cells.export.signal()
	variance = cells.variance.signal()
	busy = { job, export_job }.Signal.map(|state| if (state.job.running or state.export_job.running) Indeterminate else Idle)
	paste_context = { table: cells.counts.signal(), query, page }.Signal.map(|value| value)
	content = Ui.vstack(
		design.page,
		[
			Ui.hstack(
				design.header,
				[
					Ui.asset_image(Engine.const(Ui.asset("app-art")), { description: Decorative, width: 32, height: 32 }),
					Ui.text_with("Stock count reconciliation", design.title),
				],
			),
			Ui.text_with("Edit a Counted cell with Enter or F2. Hold Shift and use the arrows to select a range for Ctrl+V.", design.metadata),
			Ui.panel(
				design.grid_panel,
				Ui.vstack(
					design.results,
					[
						Ui.hstack(
							design.commands,
							[
								Ui.button(
									"Reverse order",
									{
										tooltip: "Reverse the order of rows in the grid",
										on_press: Engine.handle(|_| [cells.reverse.update(|reverse| !reverse)]),
									},
								),
								Ui.button(
									cells.mismatches.signal().map(|only| if (only) "All items" else "Mismatches only"),
									{
										tooltip: cells.mismatches.signal().map(|only| if (only) "Show every inventory item" else "Filter to items where counted differs from expected"),
										on_press: Engine.handle(|_| [cells.mismatches.update(|only| !only), cells.second_page.set(Bool.False)]),
									},
								),
								Ui.button(
									page.map(|second| if (second) "First page" else "Next page"),
									{
										tooltip: page.map(|second| if (second) "Return to the first page of items" else "View the remaining page of items"),
										enabled: cells.mismatches.signal().map(|only| !only),
										on_press: Engine.handle(|_| [cells.second_page.update(|second| !second)]),
									},
								),
							],
						),
						Ui.data_grid({
							label: "Stock counts",
							controller: cells.grid,
							source: TableSource({
								table: cells.counts,
								query,
								plan,
								row_key: U64.to_str,
								window_override: FixedWindow(window),
							}),
							columns: [
								{
									key: "item",
									heading: "Product",
									width: Fill,
									cell: TextCell({ value: |_, row| row.signal().map(|item| item.name) }),
								},
								{
									key: "expected",
									heading: "Expected",
									width: Fixed(106),
									align: End,
									numerals: Tabular,
									cell: TextCell({ value: |_, row| row.signal().map(|item| item.expected.to_str()) }),
								},
								{
									key: "counted",
									heading: "Counted",
									width: Fixed(106),
									align: End,
									numerals: Tabular,
									cell: TextCell({
										value: |_, row| row.signal().map(|item| item.counted.to_str()),
										tone: Tone(|_, row| row.signal().map(Stock.variance_tone)),
										presentation: Presentation(|_, row| row.signal().map(Stock.variance_presentation)),
										feedback: Feedback(|_, row| row.signal().map(|item| item.feedback)),
									}),
									editor: TextEditor({
										on_commit: |_, row| row.set_value(|item, draft| Stock.recount(item, { draft: draft })),
									}),
								},
							],
							visible_rows: 3,
							selection: CellRange({
								on_paste: Handle(
									Engine.handle_by(
										paste_context,
										|state, result|
											match result {
												Ok(batch) =>
													match paste_updates(state.table, state.query, state.page, batch) {
														Ok(table) => [cells.counts.set(table), cells.status.set("Pasted counts into the mounted grid.")]
														Err(err) => [cells.status.set(Stock.format_paste_error(err))]
													}
												Err(problem) => [cells.status.set(paste_error(problem))]
											},
									),
								),
							}),
						}),
					],
				),
			),
			Ui.panel(
				design.results_panel,
				Ui.vstack(
					design.results,
					[
						Ui.hstack(
							design.commands,
							[
								Ui.button(
									"Reconcile",
									{
										emphasis: Accent,
										icon: Engine.const(IconGlyph(Refresh)),
										tooltip: "Reconcile the current counts on a background worker",
										on_press: Engine.handle_by(
											cells.counts.signal(),
											|table, _| {
												snapshot = table.fold([], |counts, _, item| counts.append(Stock.count(item)))
												[
													cells.job.update(|before| { serial: before.serial + 1, running: Bool.True, counts: snapshot }),
													cells.status.set("Reconciling submitted counts…"),
												]
											},
										),
									},
								),
								Ui.button(
									"Cancel",
									{
										emphasis: Subtle,
										tooltip: "Cancel the active reconciliation job",
										enabled: job.map(|run| run.running),
										on_press: Engine.handle(|_| [cells.job.update(|run| { ..run, running: Bool.False }), cells.status.set("Reconciliation cancelled.")]),
									},
								),
								Ui.button(
									"Export CSV",
									{
										icon: Engine.const(IconGlyph(Download)),
										tooltip: "Export the current counts to stock-counts.csv",
										on_press: Engine.handle_by(
											cells.counts.signal(),
											|table, _| {
												snapshot = table.fold([], |counts, _, item| counts.append(Stock.count(item)))
												[
													cells.export.update(|before| { serial: before.serial + 1, running: Bool.True, counts: snapshot }),
													cells.status.set("Exporting submitted counts…"),
												]
											},
										),
									},
								),
								Ui.progress_ring(busy, { label: "Background worker progress", size: 20 }),
							],
						),
						Ui.status_text(cells.status.signal(), { text: design.summary }),
						variance_meter(design, variance),
					],
				),
			),
			Engine.watch_latest(
				job,
				|run| if (run.running) [reconcile.ask(run.counts)] else [],
				Engine.react(
					|submitted, result| {
						finish = cells.job.update(|run| { ..run, running: Bool.False })
						match result {
							Ok(totals) => [
								finish,
								cells.status.set("Submitted snapshot: ${totals.matched.to_str()} matched, ${totals.short.to_str()} short, ${totals.surplus.to_str()} surplus."),
								cells.variance.set(Measured({ total: submitted.counts.len(), different: submitted.counts.len() - totals.matched })),
							]
							Err(error) => [finish, cells.status.set("Worker failed: ${Str.inspect(error)}")]
						}
					},
				),
			),
			Engine.watch_latest(
				export_job,
				|run| if (run.running) [export_counts.ask(run.counts)] else [],
				Engine.react(
					|_, result| {
						finish = cells.export.update(|run| { ..run, running: Bool.False })
						match result {
							Ok(file) => [finish, cells.status.set("Exported ${file.name()}: ${file.size().to_str()} bytes.")]
							Err(error) => [finish, cells.status.set(export_failed(error))]
						}
					},
				),
			),
		],
	)
	bar_status = { job, export_job, variance }.Signal.map(
		|state|
			if state.job.running {
				"Reconciling snapshot…"
			} else if state.export_job.running {
				"Exporting CSV…"
			} else {
				match state.variance {
					NoSnapshot => "Ready to reconcile"
					Measured({ total, different }) => "Snapshot: ${different.to_str()} of ${total.to_str()} differ"
				}
			},
	)
	bar_view = { query, page }.Signal.map(
		|state|
			if state.query.mismatches {
				"Mismatches only"
			} else if state.page {
				"Page 2 of 2"
			} else {
				"Page 1 of 2"
			},
	)
	Ui.window(
		{
			appearance: Engine.const(design.appearance),
			status_bar: StatusBar(Dashboard.status_bar({ text: bar_status, trailing: [{ text: bar_view, width: 128 }] })),
		},
		content,
	)
}

variance_meter : StockStyle, Signal(ctx, Variance) -> Elem(ctx)
variance_meter = |design, variance| Engine.when(
	variance.map(|value| value != NoSnapshot),
	|| Ui.vstack(
		design.results,
		[
			Ui.text_with(
				variance.map(
					|value| match value {
						NoSnapshot => ""
						Measured({ total, different }) => "${different.to_str()} of ${total.to_str()} submitted lines differ"
					},
				),
				design.metric,
			),
			Ui.shader_view({
				description: Described({ label: "Share of submitted lines with a count variance" }),
				shader: Ui.asset("stock-variance"),
				width: 264,
				height: 12,
				parameters: variance.map(
					|value| [
						{
							name: "mismatch",
							value: match value {
								NoSnapshot => 0.F32
								Measured({ total, different }) => different.to_f32() / total.max(1).to_f32()
							},
						},
						{ name: "fill_red", value: channel(design.meter.fill.red) },
						{ name: "fill_green", value: channel(design.meter.fill.green) },
						{ name: "fill_blue", value: channel(design.meter.fill.blue) },
						{ name: "track_opacity", value: design.meter.track_opacity },
					],
				),
			}),
		],
	),
	|| Ui.vstack({}, []),
)

## Shader colors are normalized sRGB channels.
channel : U8 -> F32
channel = |value| value.to_f32() / 255.F32

expect Engine.mounts(main) > 0
