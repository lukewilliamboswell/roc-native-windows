app [grants, main] { pf: platform "../../../platform/main.roc" }

import Stock
import StockStyle
import pf.Charts
import pf.Dashboard
import pf.Files
import pf.FluentDataGrid
import pf.Format
import pf.Forms
import pf.Grants
import pf.Notifications
import pf.Print
import pf.Program
import pf.Signals as Engine exposing [Elem, Signal]
import pf.SignalsUi as Ui
import pf.Worker

main : Program.Program(_)
main = Engine.program_store({}, |_| store, |_| view()).with_workers([reconcile.registration(), export_counts.registration()])

grants = Grants.use([
	Grants.direct3d,
	Grants.workers,
	Grants.notifications({ app_id: "Roc.Workers" }),
	Grants.print,
])

reconcile : Worker.Task(List(Stock.Count), Stock.Summary, Worker.Never)
reconcile = Worker.task({
	name: "roc-native-windows.example/workers/reconcile",
	run!: |counts| Ok(Stock.reconcile(counts)),
})

ExportSnapshot : { order : List(Str), counts : List(Stock.Count) }

## Write the submitted counts to an RFC 4180 CSV file via `FluentDataGrid.export_csv`
## (backed by `Format.csv_table`). Each builder operation answers only the
## refusals it can meet, and `?` gathers them into `Files.BuildError`.
export_counts : Worker.Task(ExportSnapshot, Files.File, Files.BuildError)
export_counts = Worker.task({
	name: "roc-native-windows.example/workers/export",
	run!: |{ counts, order }| {
		csv = Files.build!({ name: "stock-counts.csv", mime: Mime("text/csv") })?
		columns = [
			{ key: "expected", heading: "expected" },
			{ key: "counted", heading: "counted" },
		]
		rows = counts.map(|count| [count.expected.to_str(), count.counted.to_str()])
		body = "${FluentDataGrid.export_csv(FluentDataGrid.GridController.init({ columns: order }), columns, rows, { line_ending: CrLf })}\r\n"
		csv.append!(body.to_utf8())?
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

Query : {
	reverse : Bool,
	mismatches : Bool,
	search : Str,
	status_tags : List(Str),
	expected_range : Ui.RangeValue,
	sort_spec : FluentDataGrid.MultiSort,
}

Job : { serial : U64, running : Bool, counts : List(Stock.Count) }

empty_export : ExportSnapshot
empty_export = { counts: [], order: [] }

initial_job : Job
initial_job = { serial: 0, running: Bool.False, counts: [] }

Variance : [NoSnapshot, Measured({ total : U64, different : U64, matched : U64, short : U64, surplus : U64 })]

initial_range : Ui.RangeValue
initial_range = Ui.RangeValue.{ low: 0, high: 20 }

initial_adjust : Forms.NumberSelection
initial_adjust = Number(IntVal(4))

initial_announce : Ui.AnnouncementEvent
initial_announce = { seq: 0, text: "", politeness: Assertive, kind: ActionAborted, activity: "workers-validation" }

ReconcileToast : [NoToast, SendToast({ seq : U64, body : Str })]

initial_toast : ReconcileToast
initial_toast = NoToast

initial_picked : Engine.Table(U64, {})
initial_picked = Engine.Table.empty({})

initial_tags : List(Forms.TagItem(Str))
initial_tags = []

store = Engine.store(
	Inventory,
	{
		counts: Engine.table(inventory),
		picked: Engine.table(initial_picked),
		grid: Engine.cell(FluentDataGrid.GridController.init({ target: "stock-grid" })),
		analytics_grid: Engine.cell(FluentDataGrid.GridController.init({ target: "stock-analytics-grid" })),
		analytics_mode: Engine.cell(Bool.False),
		filters_open: Engine.cell(Bool.False),
		reverse: Engine.cell(Bool.False),
		mismatches: Engine.cell(Bool.False),
		search: Engine.cell(""),
		status_tags: Engine.cell(initial_tags),
		expected_range: Engine.cell(initial_range),
		committed_range: Engine.cell(initial_range),
		quick_adjust: Engine.cell(initial_adjust),
		second_page: Engine.cell(Bool.False),
		job: Engine.cell(initial_job),
		export: Engine.cell({ serial: 0.U64, running: Bool.False, snapshot: empty_export }),
		variance: Engine.cell(NoSnapshot),
		status: Engine.cell("Edit a count, then reconcile a snapshot."),
		announce: Engine.cell(initial_announce),
		reconcile_toast: Engine.cell(initial_toast),
		print_seq: Engine.cell(0.U64),
	}.Engine.Cells,
)

cells = store.cells()

plan : Query -> Engine.QueryPlan(U64, Stock.Item, U64)
plan = |query| {
	keep: |_, item| keep_item(query, item),
	sort: |key, item| sort_key(query, key, item),
}

keep_item : Query, Stock.Item -> Bool
keep_item = |query, item| {
	mismatch_ok = !query.mismatches or item.counted != item.expected
	needle = ascii_lower(query.search.trim())
	search_ok = needle.is_empty() or ascii_lower(item.name).contains(needle)
	tag_ok = query.status_tags.is_empty() or query.status_tags.contains(Stock.status_label(item))
	exp_i = item.expected.to_i64_wrap()
	range_ok = exp_i >= query.expected_range.low and exp_i <= query.expected_range.high
	mismatch_ok and search_ok and tag_ok and range_ok
}

name_rank : Str -> U64
name_rank = |name| {
	bytes = ascii_lower(name).to_utf8()
	b0 = (bytes.get(0) ?? 0).to_u64()
	b1 = (bytes.get(1) ?? 0).to_u64()
	b2 = (bytes.get(2) ?? 0).to_u64()
	b3 = (bytes.get(3) ?? 0).to_u64()
	b0 * 16_777_216 + b1 * 65_536 + b2 * 256 + b3
}

term_rank : FluentDataGrid.SortTerm, Stock.Item -> U64
term_rank = |{ column, direction }, item| {
	raw = match column {
		"expected" => item.expected.min(1_000_000)
		"counted" => item.counted.min(1_000_000)
		"item" => name_rank(item.name) // 4_295
		_ => 0
	}
	match direction {
		Asc => raw
		Desc => 1_000_000 - raw.min(1_000_000)
	}
}

sort_key : Query, U64, Stock.Item -> U64
sort_key = |query, key, item|
	match query.sort_spec {
		[] => rank(query, key)
		[first] => term_rank(first, item) * 1_000_001 + rank(query, key)
		[first, second, ..] => term_rank(first, item) * 1_000_001 + term_rank(second, item)
	}

ascii_lower : Str -> Str
ascii_lower = |value|
	Str.from_utf8_lossy(value.to_utf8().map(|byte| if (byte >= 'A' and byte <= 'Z') byte + 32 else byte))

rank : Query, U64 -> U64
rank = |query, key| if (query.reverse) 4 - key else key

paste_error : FluentDataGrid.GridPasteError -> Str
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
			a = sort_key(query, left.key, left.row)
			b = sort_key(query, right.key, right.row)
			if a < b {
				Before
			} else if a > b {
				After
			} else if left.key < right.key {
				Before
			} else if left.key > right.key {
				After
			} else {
				Same
			}
		},
	)
	visible = ordered.drop_first(if (page) 3 else 0).take_first(3)
	replacements = Stock.paste(visible, batch)?
	Ok(replacements.fold(table, |next, change| next.update(change.key, |_| change.row)))
}

product_options : List(Forms.LookupOption(Str))
product_options = [
	{ key: "Paper", label: "Paper", subtitle: "Expected 4" },
	{ key: "Labels", label: "Labels", subtitle: "Expected 8" },
	{ key: "Folders", label: "Folders", subtitle: "Expected 3" },
	{ key: "Notebooks", label: "Notebooks", subtitle: "Expected 12" },
]

status_options : List(Forms.LookupOption(Str))
status_options = [
	{ key: "Matched", label: "Matched", subtitle: "Counted equals expected" },
	{ key: "Short", label: "Short", subtitle: "Counted below expected" },
	{ key: "Surplus", label: "Surplus", subtitle: "Counted above expected" },
]

assertive_error : Str -> Engine.Write(_)
assertive_error = |message|
	cells.announce.update(|prev| { seq: prev.seq + 1, text: message, politeness: Assertive, kind: ActionAborted, activity: "workers-error" })

summary_band_rgba : List(U8)
summary_band_rgba = [
	24,
	90,
	157,
	255,
	24,
	90,
	157,
	255,
	24,
	90,
	157,
	255,
	24,
	90,
	157,
	255,
]

view : () -> Elem(Engine.StoreRoot(_))
view = || {
	design = StockStyle.{}
	analytics_mode = cells.analytics_mode.signal()
	active_grid = { mode: analytics_mode, std: cells.grid.signal(), analytics: cells.analytics_grid.signal() }.Signal.map(
		|{ mode, std, analytics }| if (mode) analytics else std,
	)
	active_sort = active_grid.map(|grid| grid.sort_spec())
	query = {
		reverse: cells.reverse.signal(),
		mismatches: cells.mismatches.signal(),
		search: cells.search.signal(),
		status_tags: cells.status_tags.signal().map(|tags| tags.map(|t| t.key)),
		expected_range: cells.committed_range.signal(),
		sort_spec: active_sort,
	}.Signal.map(|value| value)
	page = cells.second_page.signal()
	window = page.map(|second| { start: if (second) 3 else 0, count: 3 })
	job = cells.job.signal()
	export_job = cells.export.signal()
	variance = cells.variance.signal()
	busy = { job, export_job }.Signal.map(|state| if (state.job.running or state.export_job.running) Indeterminate else Idle)
	paste_context = { table: cells.counts.signal(), query, page }.Signal.map(|value| value)
	kpi_matched = variance.map(
		|v| match v {
			NoSnapshot => "—"
			Measured({ matched, .. }) => Format.integer(matched.to_i64_wrap(), {})
		},
	)
	kpi_short = variance.map(
		|v| match v {
			NoSnapshot => "—"
			Measured({ short, .. }) => Format.integer(short.to_i64_wrap(), {})
		},
	)
	kpi_surplus = variance.map(
		|v| match v {
			NoSnapshot => "—"
			Measured({ surplus, .. }) => Format.integer(surplus.to_i64_wrap(), {})
		},
	)
	content = Ui.vstack(
		design.page,
		[
			Ui.announce(cells.announce.signal()),
			Ui.hstack(
				design.header,
				[
					Ui.asset_image(Engine.const(Ui.asset("app-art")), { description: Decorative, width: 32, height: 32 }),
					Ui.text_with("Stock count reconciliation", design.title),
				],
			),
			Ui.text_with("Edit a Counted cell with Enter or F2. Hold Shift and use the arrows to select a range for Ctrl+V.", design.metadata),
			Dashboard.stat_strip({
				items: [
					{ key: "matched", label: Engine.const("Matched lines"), value: kpi_matched },
					{ key: "short", label: Engine.const("Short units"), value: kpi_short },
					{ key: "surplus", label: Engine.const("Surplus units"), value: kpi_surplus },
				],
			}),
			Engine.element(
				"prim-box",
				[Print.target("stock-report-target"), Engine.attr("layout-dir", "column"), Engine.attr("layout-w", "100%"), Engine.attr("layout-gap", "10")],
				[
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
										Ui.button(
											analytics_mode.map(|on| if (on) "Standard grid" else "Analytics & Multi-select"),
											{
												emphasis: Subtle,
												tooltip: Engine.const("Toggle inline sparkline/bullet microcharts, status pills, sticky totals, and MultiRow checkboxes"),
												on_press: Engine.handle(|_| [cells.analytics_mode.update(|on| !on)]),
											},
										),
										Ui.button(
											cells.filters_open.signal().map(|open| if (open) "Hide filters" else "Filters & Quick Adjust"),
											{
												emphasis: Subtle,
												tooltip: Engine.const("Show NumberBox quick adjust, AutoSuggestBox, TagPicker, and RangeSlider filters"),
												on_press: Engine.handle(|_| [cells.filters_open.update(|open| !open)]),
											},
										),
									],
								),
								Engine.when(
									cells.filters_open.signal(),
									|| filter_panel(design),
									|| Ui.empty(),
								),
								Engine.when(
									analytics_mode,
									|| analytics_stock_grid(query),
									|| standard_stock_grid(query, window, paste_context),
								),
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
													{ table: cells.counts.signal(), grid: active_grid }.Signal,
													|{ table, grid }, _| {
														snapshot = table.fold([], |counts, _, item| counts.append(Stock.count(item)))
														[
															cells.export.update(|before| { serial: before.serial + 1, running: Bool.True, snapshot: { counts: snapshot, order: grid.column_order() } }),
															cells.status.set("Exporting submitted counts…"),
														]
													},
												),
											},
										),
										Ui.button(
											"Print Report",
											{
												icon: Engine.const(IconGlyph(Codepoint(0xE749))),
												tooltip: Engine.const("Print the stock counts table and summary band"),
												on_press: Engine.handle(|_| [cells.print_seq.update(|n| n + 1)]),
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
				],
			),
			Engine.watch_latest(
				job,
				|run| if (run.running) [reconcile.ask(run.counts)] else [],
				Engine.react(
					|submitted, result| {
						finish = cells.job.update(|run| { ..run, running: Bool.False })
						match result {
							Ok(totals) => {
								summary_text = "Submitted snapshot: ${totals.matched.to_str()} matched, ${totals.short.to_str()} short, ${totals.surplus.to_str()} surplus."
								[
									finish,
									cells.status.set(summary_text),
									cells.variance.set(
										Measured({
											total: submitted.counts.len(),
											different: submitted.counts.len() - totals.matched,
											matched: totals.matched,
											short: totals.short,
											surplus: totals.surplus,
										}),
									),
									cells.reconcile_toast.update(
										|prev| {
											seq = match prev {
												NoToast => 1
												SendToast({ seq: n, .. }) => n + 1
											}
											SendToast({ seq, body: summary_text })
										},
									),
								]
							}
							Err(error) => {
								msg = "Worker failed: ${Str.inspect(error)}"
								[finish, cells.status.set(msg), assertive_error(msg)]
							}
						}
					},
				),
			),
			Engine.watch(
				cells.reconcile_toast.signal(),
				|toast| match toast {
					NoToast => []
					SendToast({ body, .. }) => [
						Notifications.send({
							title: "Reconciliation complete",
							body,
							tag: "reconcile",
							group: "workers",
						}),
					]
				},
				Engine.ignore({}),
			),
			Engine.watch_latest(
				export_job,
				|run| if (run.running) [export_counts.ask(run.snapshot)] else [],
				Engine.react(
					|_, result| {
						finish = cells.export.update(|run| { ..run, running: Bool.False })
						match result {
							Ok(file) => [finish, cells.status.set("Exported ${file.name()}: ${file.size().to_str()} bytes.")]
							Err(error) => {
								msg = export_failed(error)
								[finish, cells.status.set(msg), assertive_error(msg)]
							}
						}
					},
				),
			),
			Engine.watch_latest(
				cells.print_seq.signal(),
				|seq|
					if seq == 0 {
						[]
					} else {
						[
							Print.pages({
								doc_name: "Stock Counts Report",
								quality: Draft,
								pages: [
									SceneRef("stock-report-target"),
									RasterRgba({ width: 2, height: 2, rgba: summary_band_rgba }),
								],
							}),
						]
					},
				Engine.react(
					|_, result| match result {
						Ok({ pages_printed, copies }) =>
							[cells.status.set("Printed Stock Counts Report (${pages_printed.to_str()} pages, ${copies.to_str()} copy).")]
						Err(Cancelled) =>
							[cells.status.set("Print report cancelled.")]
						Err(problem) => {
							msg = "Print failed: ${Str.inspect(problem)}"
							[cells.status.set(msg), assertive_error(msg)]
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
					Measured({ total, different, .. }) => "Snapshot: ${different.to_str()} of ${total.to_str()} differ"
				}
			},
	)
	bar_view = { query, page, mode: analytics_mode }.Signal.map(
		|state|
			if state.mode {
				"Analytics view"
			} else if state.query.mismatches {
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
		Ui.scroll_view({}, content),
	)
}

standard_stock_grid = |query, window, paste_context|
	FluentDataGrid.signals_view({
		id: "stock",
		label: "Stock counts",
		controller: cells.grid,
		resizable_columns: Bool.True,
		reorderable_columns: Bool.True,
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
				pin: PinLeft,
				sortable: Bool.True,
				cell: TextCell({ value: |_, row| row.signal().map(|item| item.name) }),
			},
			{
				key: "expected",
				heading: "Expected",
				width: Fixed(106),
				align: End,
				numerals: Tabular,
				sortable: Bool.True,
				cell: TextCell({ value: |_, row| row.signal().map(|item| item.expected.to_str()) }),
			},
			{
				key: "counted",
				heading: "Counted",
				width: Fixed(106),
				align: End,
				numerals: Tabular,
				sortable: Bool.True,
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
									Err(err) => {
										msg = Stock.format_paste_error(err)
										[cells.status.set(msg), assertive_error(msg)]
									}
								}
							Err(problem) => {
								msg = paste_error(problem)
								[cells.status.set(msg), assertive_error(msg)]
							}
						},
				),
			),
		}),
	})

analytics_stock_grid = |query| {
	all_table = cells.counts.signal()
	picked_count = cells.picked.signal().map(|t| t.len())
	total_expected = all_table.map(|t| Format.integer(t.fold(0.I64, |acc, _, item| acc + item.expected.to_i64_wrap()), {}))
	total_counted = all_table.map(|t| Format.integer(t.fold(0.I64, |acc, _, item| acc + item.counted.to_i64_wrap()), {}))
	net_variance = all_table.map(
		|t| {
			delta = t.fold(0.I64, |acc, _, item| acc + Stock.variance_delta(item))
			Format.delta(delta.to_f64(), { decimals: 0 })
		},
	)
	Ui.vstack(
		{ spacing: 6, align: Stretch },
		[
			Ui.hstack(
				{ spacing: 8, align: Center },
				[
					Engine.element(
						"prim-text",
						[
							Engine.test_id("picked-summary"),
							Engine.attr("color", "@text.secondary"),
							Engine.attr("text-style", "caption"),
						],
						[Engine.text_s(picked_count.map(|n| "${n.to_str()} row(s) selected"))],
					),
					Ui.spacer(),
					Ui.button(
						"Select all rows",
						{
							emphasis: Subtle,
							on_press: Engine.handle_by(
								all_table,
								|table, _| {
									next = table.fold(Engine.Table.empty({}), |acc, k, _| acc.put(k, {}))
									[cells.picked.set(next)]
								},
							),
						},
					),
					Ui.button(
						"Clear selection",
						{
							emphasis: Subtle,
							enabled: picked_count.map(|n| n > 0),
							on_press: Engine.handle(|_| [cells.picked.set(Engine.Table.empty({}))]),
						},
					),
				],
			),
			Engine.element(
				"prim-box",
				[Engine.test_id("analytics-stock-grid"), Engine.attr("layout-dir", "column"), Engine.attr("layout-w", "100%")],
				[
					FluentDataGrid.signals_view({
						id: "analytics",
						label: "Stock counts",
						controller: cells.analytics_grid,
						resizable_columns: Bool.True,
						reorderable_columns: Bool.True,
						source: TableSource({
							table: cells.counts,
							query,
							plan,
							row_key: U64.to_str,
						}),
						columns: [
							{
								key: "item",
								heading: "Product",
								width: Fixed(110),
								pin: PinLeft,
								sortable: Bool.True,
								summary: Summary(Engine.const("Totals")),
								cell: TextCell({ value: |_, row| row.signal().map(|item| item.name) }),
							},
							{
								key: "expected",
								heading: "Expected",
								width: Fixed(82),
								align: End,
								numerals: Tabular,
								sortable: Bool.True,
								summary: Summary(total_expected),
								cell: TextCell({ value: |_, row| row.signal().map(|item| Format.integer(item.expected.to_i64_wrap(), {})) }),
							},
							{
								key: "counted",
								heading: "Counted",
								width: Fixed(82),
								align: End,
								numerals: Tabular,
								sortable: Bool.True,
								summary: Summary(total_counted),
								cell: TextCell({
									value: |_, row| row.signal().map(|item| Format.integer(item.counted.to_i64_wrap(), {})),
									tone: Tone(|_, row| row.signal().map(Stock.variance_tone)),
									presentation: Presentation(|_, row| row.signal().map(Stock.variance_presentation)),
									feedback: Feedback(|_, row| row.signal().map(|item| item.feedback)),
								}),
								editor: TextEditor({
									on_commit: |_, row| row.set_value(|item, draft| Stock.recount(item, { draft: draft })),
								}),
							},
							{
								key: "status",
								heading: "Status",
								width: Fixed(88),
								summary: Summary(net_variance),
								cell: CustomCell(
									|key, row|
										Engine.element(
											"prim-box",
											[Engine.test_id_s(key.map(|k| "stock-status-${k.to_str()}"))],
											[
												Ui.badge(
													row.signal().map(Stock.status_label),
													{ tone: row.signal().map(Stock.variance_tone) },
												),
											],
										),
								),
							},
							{
								key: "trend",
								heading: "Trend",
								width: Fixed(96),
								cell: CustomCell(
									|_, row|
										Charts.sparkline({
											values: row.signal().map(Stock.trend_points),
											width: Fixed(84),
											height: 22,
											description: Described({ label: row.signal().map(|item| "${item.name} count trend") }),
										}),
								),
							},
							{
								key: "target",
								heading: "Target",
								width: Fixed(108),
								cell: CustomCell(
									|_, row|
										Charts.bullet_chart({
											value: row.signal().map(|item| item.counted.to_f64()),
											target: row.signal().map(|item| item.expected.to_f64()),
											ranges: [6.0, 12.0, 20.0],
											width: Fixed(96),
											height: 18,
											label: row.signal().map(|item| "${item.name} counted vs expected"),
										}),
								),
							},
						],
						visible_rows: 4,
						selection: MultiRow({
							selected: cells.picked,
							on_toggle: Engine.handle(|k| [cells.picked.update(|t| if (t.contains(k)) t.remove(k) else t.put(k, {}))]),
							on_toggle_all: Handle(
								Engine.handle_by(
									all_table,
									|table, check_all|
										if check_all {
											[cells.picked.set(table.fold(Engine.Table.empty({}), |acc, k, _| acc.put(k, {})))]
										} else {
											[cells.picked.set(Engine.Table.empty({}))]
										},
								),
							),
						}),
					}),
				],
			),
		],
	)
}

filter_panel = |design| {
	range_sig = cells.expected_range.signal()
	Engine.element(
		"prim-box",
		[Engine.test_id("stock-filters-panel"), Engine.attr("layout-dir", "column"), Engine.attr("layout-w", "100%"), Engine.attr("layout-gap", "8")],
		[
			Ui.hstack(
				{ spacing: 10, align: End },
				[
					Ui.flex(
						1,
						Forms.auto_suggest_box({
							label: Engine.const("Filter product"),
							value: cells.search.signal(),
							source: Local({ options: Engine.const(product_options), filter: Fuzzy }),
							placeholder: "Paper, Labels, Folders...",
							on_input: Engine.handle(|text| [cells.search.set(text), cells.second_page.set(Bool.False)]),
							on_submit: Engine.handle(
								|sub| match sub {
									SubmittedText(text) => [cells.search.set(text), cells.second_page.set(Bool.False)]
									ChosenOption(opt) => [cells.search.set(opt.key), cells.second_page.set(Bool.False)]
								},
							),
						}),
					),
					Ui.flex(
						1,
						Forms.tag_picker({
							label: Engine.const("Variance tags"),
							selected: cells.status_tags.signal(),
							source: Local({ options: Engine.const(status_options), filter: Contains }),
							placeholder: "Matched, Short, Surplus",
							on_change: Engine.handle(|tags| [cells.status_tags.set(tags), cells.second_page.set(Bool.False)]),
						}),
					),
				],
			),
			Ui.hstack(
				{ spacing: 10, align: End },
				[
					Forms.number_box(
						cells.quick_adjust.signal(),
						{
							label: Engine.const("Quick Paper count"),
							kind: Int,
							format: Grouped,
							min: Engine.const(Number(IntVal(0))),
							max: Engine.const(Number(IntVal(1_000_000))),
							accepts_expression: Bool.True,
							spin_buttons: Inline,
							width: Fixed(180),
							on_change: Engine.handle(
								|sel| match sel {
									Number(IntVal(v)) if v >= 0 => {
										u = v.to_u64_wrap()
										[
											cells.quick_adjust.set(sel),
											cells.counts.update(|t| t.update(1, |item| { ..item, counted: u, feedback: Clear })),
										]
									}
									_ => [cells.quick_adjust.set(sel)]
								},
							),
						},
					),
					Ui.flex(
						1,
						Ui.vstack(
							{ spacing: 4, align: Stretch },
							[
								Ui.range_slider(
									range_sig,
									{
										label: Engine.const("Expected range"),
										range: { min: 0, max: 20 },
										step: 1,
										show_value_tooltip: Bool.True,
										on_change: Engine.handle(|r| [cells.expected_range.set(r)]),
										on_change_committed: Handle(Engine.handle(|r| [cells.committed_range.set(r), cells.second_page.set(Bool.False)])),
									},
								),
								Ui.text_with(
									cells.committed_range.signal().map(|r| "Expected filter: ${r.low.to_str()}–${r.high.to_str()}"),
									design.metadata,
								),
							],
						),
					),
				],
			),
		],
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
						Measured({ total, different, .. }) => "${different.to_str()} of ${total.to_str()} submitted lines differ"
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
								Measured({ total, different, .. }) => different.to_f32() / total.max(1).to_f32()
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

## The worker exports numeric columns in the order shown when the user clicked Export.
expect {
	cols = [{ key: "expected", heading: "expected" }, { key: "counted", heading: "counted" }]
	rows = [["4", "4"], ["8", "8"], ["3", "3"], ["12", "12"]]
	csv = "${FluentDataGrid.export_csv(FluentDataGrid.GridController.init({}), cols, rows, { line_ending: CrLf })}\r\n"
	moved = FluentDataGrid.GridController.init({ columns: ["counted", "item", "expected"] })
	csv.count_utf8_bytes() == 40 and FluentDataGrid.export_csv(moved, cols, [["4", "3"]], { line_ending: CrLf }) == "counted,expected\r\n3,4"
}

## Equal expected and counted amounts match.
expect Stock.status_label(Stock.new("Paper", 4)) == "Matched"

## A count below the expected amount is short.
expect Stock.status_label({ ..Stock.new("Paper", 4), counted: 2 }) == "Short"

## A count above the expected amount is surplus.
expect Stock.status_label({ ..Stock.new("Paper", 4), counted: 7 }) == "Surplus"

## The inventory screen mounts with both worker tasks registered.
expect Program.mounts(main) > 0
