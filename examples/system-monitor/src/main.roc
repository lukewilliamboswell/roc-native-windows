app [grants, main] { logic: "../logic/main.roc", pf: platform "../../../platform/main.roc" }

import logic.Monitor
import pf.Charts
import pf.Clock
import pf.FluentDataGrid
import pf.Format
import pf.Grants
import pf.Program
import pf.Signals as Engine exposing [Elem, Signal]
import pf.SignalsUi as Ui
import pf.Telemetry

main : Program.Program(_)
main = Engine.program_store({}, |_| store, |_| view())

grants = Grants.use([Grants.telemetry])

History : List(Telemetry.SystemSample)

Sampling : [Live, Paused(U64)]

empty_history : History
empty_history = []

empty_processes : Engine.Table(U32, Telemetry.Process)
empty_processes = Engine.Table.empty({})

initial_mode : Sampling
initial_mode = Live

store = Engine.store(
	SystemMonitor,
	{
		mode: Engine.cell(initial_mode),
		interval: Engine.cell("normal"),
		page: Engine.cell("performance"),
		history: Engine.cell(empty_history),
		sequence: Engine.cell(0.U64),
		status: Engine.cell("Taking first sample…"),
		query: Engine.cell(""),
		processes: Engine.table(empty_processes),
		count: Engine.cell(0.U64),
		process_status: Engine.cell(""),
		visibility: Engine.cell(Charts.Core.SeriesVisibility.all_visible),
		controller: Engine.cell(
			FluentDataGrid.GridController.init({
				target: "process-grid",
				sort: [{ column: "cpu", direction: Desc }],
			}),
		),
	}.Engine.Cells,
)

cells = store.cells()

interval_ms : Str -> Clock.Milliseconds
interval_ms = |key| match key {
	"fast" => 250
	"normal" => 1_000
	"slow" => 2_000
	_ => crash "System Monitor: unknown sampling interval"
}

message : Telemetry.Error -> Str
message = |error| match error {
	NotGranted => "This build needs Grants.telemetry."
	Unavailable => "Windows could not read the counters. Pause and try sampling once."
	Refused => "The host is busy. Try a longer interval."
}

view : () -> Elem(Engine.StoreRoot(_))
view = || {
	mode = cells.mode.signal()
	interval = cells.interval.signal()
	page = cells.page.signal()
	history = cells.history.signal()
	sampling = Engine.watch_latest(
		{ mode, interval }.Signal,
		|settings| match settings.mode {
			Live => [Telemetry.watch_system({ interval_ms: interval_ms(settings.interval) })]
			Paused(0) => []
			Paused(_) => [Telemetry.sample_system({})]
		},
		Engine.react(
			|_, result| match result {
				Ok(sample) => [
					cells.history.update(|samples| Monitor.append_sample(samples, sample)),
					cells.sequence.update(|n| n + 1),
					cells.status.set(""),
				]
				Err(error) => [cells.status.set(message(error))]
			},
		),
	)
	processes = Engine.watch_latest(
		{ page, sequence: cells.sequence.signal(), paused: mode.map(|s| s == Paused(0)) }.Signal,
		|trigger| if (trigger.page == "processes" and !trigger.paused) [Telemetry.list_processes({})] else [],
		Engine.react(
			|_, result| match result {
				Ok(rows) => {
					table = Engine.Table.from_list(rows.map(|process| { key: process.process_id, row: process })) ?? crash "System Monitor: duplicate PID in Windows snapshot"
					[
						cells.processes.set(table),
						cells.count.set(rows.len()),
						cells.process_status.set(""),
					]
				}
				Err(error) => [cells.process_status.set(message(error))]
			},
		),
	)

	Ui.window(
		{
			title: Engine.const(Title("System Monitor")),
			appearance: Engine.const({ scheme: FollowSystem, accent: SystemAccent, backdrop: Mica }),
			startup: { size: Size({ width: 1120, height: 860 }) },
			min_size: Engine.const(Constrained({ width: Dip(720), height: Dip(540) })),
		},
		Ui.vstack(
			{ spacing: 12, padding: 16, align: Stretch },
			[
				sampling,
				processes,
				Ui.hstack(
					{ spacing: 12, align: Center, stack_below: 680 },
					[
						Ui.hstack(
							{ spacing: 12, align: Center },
							[
								Ui.text_with("System Monitor", { style: Title }),
								Ui.badge(mode.map(|s| if (s == Live) "Live" else "Paused"), { tone: mode.map(|s| if (s == Live) Positive else Warning) }),
							],
						),
						Ui.spacer(),
						Ui.hstack(
							{ spacing: 8, align: Center },
							[
								Ui.combo_box(
									{
										label: "Sampling interval",
										label_visibility: AccessibleOnly,
										selected: interval.map(|key| Selected(key)),
										width: Fixed(128),
										enabled: mode.map(|s| s == Live),
										on_select: Engine.handle(
											|choice| match choice {
												Selected(key) => [cells.interval.set(key)]
												NoSelection => []
											},
										),
									},
									Ui.options([
										{ key: "fast", label: "250 ms" },
										{ key: "normal", label: "1 s" },
										{ key: "slow", label: "2 s" },
									]),
								),
								Ui.button(
									"Sample once",
									{
										enabled: mode.map(|s| s != Live),
										on_press: Engine.handle(
											|_| [
												cells.mode.update(
													|s| match s {
														Paused(n) => Paused(n + 1)
														Live => Live
													},
												),
											],
										),
									},
								),
								Ui.button(
									mode.map(|s| if (s == Live) "Pause" else "Resume"),
									{
										emphasis: Accent,
										on_press: Engine.handle(|_| [cells.mode.update(|s| if (s == Live) Paused(0) else Live)]),
									},
								),
							],
						),
					],
				),
				Ui.text_with(
					{ samples: history, status: cells.status.signal() }.Signal.map(
						|state| match state.samples.last() {
							Ok(latest) if state.status.is_empty() => "Samples · ${state.samples.len().to_str()} of 60    Uptime · ${duration(latest.uptime_ms)}"
							_ => state.status
						},
					),
					{ style: Caption, tone: SecondaryText },
				),
				Ui.flex(
					1,
					Ui.tabs(
						{
							label: "View",
							selected: page,
							on_select: Engine.handle(|key| [cells.page.set(key)]),
							label_visibility: AccessibleOnly,
						},
						[Ui.tab("performance", "Performance"), Ui.tab("processes", "Processes")],
						Engine.switch(
							page,
							["performance", "processes"],
							|key| match key {
								"performance" => performance(history)
								_ => process_grid()
							},
						),
					),
				),
			],
		),
	)
}

duration : U64 -> Str
duration = |ms| {
	minutes = ms // 60_000
	"${(minutes // 60).to_str()} h ${(minutes % 60).to_str()} min"
}

percent : F32 -> Str
percent = |value| "${Format.number(value.to_f64(), { max_decimals: 1 })}%"

card : Signal(ctx, Str), Elem(ctx) -> Elem(ctx)
card = |heading, content| Ui.panel(
	{ surface: Elevated, border: Subtle, width: Fill, padding: 12, radius: 8 },
	Ui.vstack({ spacing: 6, align: Stretch }, [Ui.text_with(heading, { style: BodyStrong }), content]),
)

series : History, { label : Str, token : Str, value : Telemetry.SystemSample -> F64 } -> Charts.LineSeries
series = |samples, { label, token, value }| {
	token,
	key: label,
	label,
	points: samples.map_with_index(|sample, index| { x: index.to_f64(), y: value(sample) }),
}

performance : Signal(Engine.StoreRoot(_), History) -> Elem(Engine.StoreRoot(_))
performance = |history| {
	latest = history.map(|samples| samples.last())
	cores = latest.map(|result| result.map_ok(|s| s.cpu_per_core_percent) ?? [])
	adapters = latest.map(|result| result.map_ok(|s| s.gpus) ?? [])
	visibility = cells.visibility.signal()
	legend = |labels| Charts.legend({
		items: Engine.const([
			{ key: labels.first, label: labels.first, token: "@viz.1" },
			{ key: labels.second, label: labels.second, token: "@viz.2" },
		]),
		visibility,
		on_toggle: Engine.handle(|key| [cells.visibility.update(|current| current.toggle(key))]),
	})
	Ui.scroll_view(
		{},
		Ui.vstack(
			{ spacing: 12, align: Stretch, padding: Edges({ top: 0, right: 12, bottom: 0, left: 0 }) },
			[
				Ui.grid(
					{ columns: AutoFill({ min_width: 410 }) },
					[
						card(
							latest.map(|sample| sample.map_ok(|s| "CPU · ${percent(s.cpu_total_percent)}") ?? "CPU"),
							Charts.area_chart({
								series: history.map(|samples| [series(samples, { label: "CPU %", token: "@viz.2", value: |s| s.cpu_total_percent.to_f64() })]),
								description: Described({ label: "CPU load in percent" }),
								height: Fixed(146),
							}),
						),
						card(
							cores.map(|values| "${values.len().to_str()} logical processors"),
							Charts.bar_chart({
								categories: cores.map(|values| values.map_with_index(|_, index| index.to_str())),
								series: cores.map(|values| [{ key: "cores", label: "CPU %", values: values.map(|p| p.to_f64()) }]),
								description: Described({ label: "CPU load by logical processor" }),
								height: Fixed(146),
							}),
						),
						card(
							latest.map(|sample| sample.map_ok(|s| "Memory · ${Format.bytes(s.memory_used_bytes, {})} of ${Format.bytes(s.memory_total_bytes, {})}") ?? "Memory"),
							Charts.area_chart({
								series: history.map(|samples| [series(samples, { label: "RAM GiB", token: "@viz.3", value: |s| s.memory_used_bytes.to_f64() / 1073741824.0 })]),
								description: Described({ label: "Physical memory in GiB" }),
								height: Fixed(146),
							}),
						),
						card(
							latest.map(|sample| sample.map_ok(|s| "Commit · ${Format.bytes(s.commit_used_bytes, {})} of ${Format.bytes(s.commit_limit_bytes, {})}") ?? "Commit"),
							Charts.area_chart({
								series: history.map(|samples| [series(samples, { label: "Commit GiB", token: "@viz.4", value: |s| s.commit_used_bytes.to_f64() / 1073741824.0 })]),
								description: Described({ label: "Committed memory in GiB" }),
								height: Fixed(146),
							}),
						),
						card(
							latest.map(|sample| sample.map_ok(|s| "Disk · Read ${Format.bytes(s.disk_read_bytes_per_sec, {})}/s · Write ${Format.bytes(s.disk_write_bytes_per_sec, {})}/s") ?? "Disk"),
							Ui.vstack(
								{ spacing: 4, align: Stretch },
								[
									legend({ first: "Read", second: "Write" }),
									Charts.line_chart({
										visibility,
										series: history.map(
											|samples| [
												series(samples, { label: "Read", token: "@viz.1", value: |s| s.disk_read_bytes_per_sec.to_f64() / 1048576.0 }),
												series(samples, { label: "Write", token: "@viz.2", value: |s| s.disk_write_bytes_per_sec.to_f64() / 1048576.0 }),
											],
										),
										description: Described({ label: "Disk reads and writes in MiB per second" }),
										height: Fixed(122),
									}),
								],
							),
						),
						card(
							latest.map(|sample| sample.map_ok(|s| "Network · In ${Format.bytes(s.network_received_bytes_per_sec, {})}/s · Out ${Format.bytes(s.network_sent_bytes_per_sec, {})}/s") ?? "Network"),
							Ui.vstack(
								{ spacing: 4, align: Stretch },
								[
									legend({ first: "In", second: "Out" }),
									Charts.line_chart({
										visibility,
										series: history.map(
											|samples| [
												series(samples, { label: "In", token: "@viz.1", value: |s| s.network_received_bytes_per_sec.to_f64() / 1048576.0 }),
												series(samples, { label: "Out", token: "@viz.2", value: |s| s.network_sent_bytes_per_sec.to_f64() / 1048576.0 }),
											],
										),
										description: Described({ label: "Network traffic in MiB per second" }),
										height: Fixed(122),
									}),
								],
							),
						),
					],
				),
				Engine.each(
					{ adapters, history }.Signal.map(
						|state| Engine.Rows.distinct(
							state.adapters.map_with_index(
								|gpu, index| {
									gpu,
									index,
									usage: state.history.keep_oks(
										|sample| {
											reading = sample.gpus.get(index)?
											if (reading.name == gpu.name) Ok(reading.dedicated_used_bytes.to_f64()) else Err(OtherAdapter)
										},
									),
								},
							),
							|entry| entry.index.to_str(),
						),
					),
					|row| {
						adapter = row.item().map(|entry| entry.gpu)
						card(
							adapter.map(|gpu| gpu.name),
							Ui.hstack(
								{ spacing: 12, align: Center },
								[
									Charts.sparkline({ values: row.item().map(|entry| entry.usage), width: Fixed(125), color_token: "@viz.4" }),
									Ui.text(adapter.map(|gpu| "Dedicated memory · ${Format.bytes(gpu.dedicated_used_bytes, {})} in use · ${Format.bytes(gpu.dedicated_budget_bytes, {})} app budget")),
								],
							),
						)
					},
				),
			],
		),
	)
}

process_grid : () -> Elem(Engine.StoreRoot(_))
process_grid = || {
	search = cells.query.signal()
	ordering = cells.controller.signal().map(|controller| controller.sort_spec())
	Ui.vstack(
		{ spacing: 10, align: Stretch },
		[
			Ui.hstack(
				{ spacing: 12, align: End },
				[
					Ui.flex(
						1,
						Ui.search_box(
							search,
							{
								label: "Filter processes",
								placeholder: "Executable name or process ID",
								on_input: Engine.handle(|text| [cells.query.set(text)]),
							},
						),
					),
					Ui.hstack(
						{ padding: Edges({ top: 0, right: 0, bottom: 6, left: 0 }) },
						[
							Ui.text({ count: cells.count.signal(), status: cells.process_status.signal() }.Signal.map(|info|
								if (info.status.is_empty()) "${info.count.to_str()} processes sampled" else info.status)),
						],
					),
				],
			),
			FluentDataGrid.data_grid({
				id: "processes",
				label: "Running processes",
				controller: cells.controller,
				source: TableSource({
					table: cells.processes,
					query: { search, ordering }.Signal,
					plan: |query| {
						keep: |_, row| Monitor.matches(row, query.search),
						sort: |_, row| Monitor.sort_key(row, query.ordering),
					},
					row_key: U32.to_str,
				}),
				density: Compact,
				visible_rows: 16,
				height: Fill,
				columns: [
					{ key: "name", heading: "Process", width: Fill, pin: PinLeft, cell: TextCell({ value: |_, row| row.signal().map(|p| p.name) }) },
					{ key: "pid", heading: "PID", width: Fixed(90), align: End, numerals: Tabular, sortable: Bool.True, cell: TextCell({ value: |_, row| row.signal().map(|p| p.process_id.to_str()) }) },
					{ key: "cpu", heading: "CPU", width: Fixed(90), align: End, numerals: Tabular, sortable: Bool.True, cell: TextCell({ value: |_, row| row.signal().map(|p| percent(p.cpu_percent)) }) },
					{ key: "working", heading: "Working set", width: Fixed(144), align: End, numerals: Tabular, sortable: Bool.True, cell: TextCell({ value: |_, row| row.signal().map(|p| Format.bytes(p.working_set_bytes, {})) }) },
					{ key: "private", heading: "Private bytes", width: Fixed(148), align: End, numerals: Tabular, sortable: Bool.True, cell: TextCell({ value: |_, row| row.signal().map(|p| Format.bytes(p.private_bytes, {})) }) },
					{ key: "threads", heading: "Threads", width: Fixed(108), align: End, numerals: Tabular, sortable: Bool.True, cell: TextCell({ value: |_, row| row.signal().map(|p| p.thread_count.to_str()) }) },
					{ key: "handles", heading: "Handles", width: Fixed(108), align: End, numerals: Tabular, sortable: Bool.True, cell: TextCell({ value: |_, row| row.signal().map(|p| p.handle_count.to_str()) }) },
				],
			}),
		],
	)
}
