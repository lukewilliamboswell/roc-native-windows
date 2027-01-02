app [grants, main] { pf: platform "../../../platform/main.roc" }

import Bench exposing [Config]
import BenchStyle
import pf.Canvas
import pf.Charts
import pf.Clock
import pf.FluentDataGrid
import pf.Format
import pf.GeoMap
import pf.Grants
import pf.Look
import pf.Program
import pf.Signals as Engine exposing [Elem, Signal]
import pf.SignalsUi as Ui
import pf.Viz

## One app per benchmark scenario. Boot storage picks the scenario and its
## size, and every scenario shares the commands that change its rows.
main : Program.Program(_)
main = Engine.program_store(
	{ storage_keys: [Bench.scenario_key, Bench.size_key], max_inflight: 1_000_000 },
	|boot| store.with_initial(cells.items, Bench.items(Bench.row_count(Bench.from_boot(boot)))),
	|boot| view(Bench.from_boot(boot)),
)

grants = Grants.use([Grants.image_codecs, Grants.direct3d])

initial_crosshair : Charts.Core.CrosshairState
initial_crosshair = NoCrosshair

initial_brush : Charts.Core.BrushSelection
initial_brush = NoBrush

initial_map_selected : Set(Str)
initial_map_selected = Set.empty()

store = Engine.store(
	BenchRoom,
	{
		items: Engine.table(Engine.Table.empty({})),
		grid: Engine.cell(FluentDataGrid.GridController.init({ target: "bench-grid" })),
		virtual_grid: Engine.cell(FluentDataGrid.GridController.init({ target: "bench-virtual-grid" })),
		query: Engine.cell({ reverse: Bool.False, evens: Bool.False }),
		shown: Engine.cell(Bool.True),
		dark: Engine.cell(Bool.False),
		high_contrast: Engine.cell(Bool.False),
		phase: Engine.cell(0.U64),
		ticks: Engine.cell(0.U64),
		viewport: Engine.cell(Canvas.viewport_rest),
		crosshair: Engine.cell(initial_crosshair),
		brush: Engine.cell(initial_brush),
		export_seq: Engine.cell(0.U64),
		export_status: Engine.cell("idle"),
		map_selected: Engine.cell(NoSelection),
		map_selected_ids: Engine.cell(initial_map_selected),
		map_gesture: Engine.cell("none"),
	}.Engine.Cells,
)

cells = store.cells()

design = BenchStyle.{}

view : Config -> Elem(Engine.StoreRoot(_))
view = |config| match config.scenario {
	Windows => Ui.windows(
		rows(
			|key, row| Ui.window(
				{
					appearance: appearance(),
					title: key.map(|index| if (index == 0) Title("Bench") else Title("Window ${index.to_str()}")),
					startup: { size: Size({ width: 320, height: 200 }) },
					close: Handle(Engine.handle_by(key, |index, _| [cells.items.update(|table| table.remove(index))])),
				},
				Engine.when(key.map(|index| index == 0), || windows_page(config), || Ui.text(item_label(key, row))),
			),
		),
	)
	_ => Ui.window({ appearance: appearance(), title: Engine.const(Title("Bench")) }, page(config))
}

appearance = || cells.dark.signal().map(|dark| Look.AppearanceProps.{ scheme: if (dark) Dark else Light })

page_chrome = |config, body| Ui.vstack(
	design.page,
	[
		Ui.text_with(Engine.const("${Bench.name(config.scenario)}: ${config.size.to_str()}"), design.title),
		Ui.hstack(
			design.commands,
			[
				command("Change one", [cells.items.update(Bench.change_one)]),
				command("Change tenth", [cells.items.update(Bench.change_tenth)]),
				command("Change all", [cells.items.update(Bench.change_all)]),
				command("Reorder", [cells.query.update(|query| { ..query, reverse: !query.reverse })]),
				command("Filter", [cells.query.update(|query| { ..query, evens: !query.evens })]),
			],
		),
		Ui.hstack(
			design.commands,
			[
				command("Toggle", [cells.shown.update(|shown| !shown)]),
				command("Switch appearance", [cells.dark.update(|dark| !dark)]),
				command("Advance shader", [cells.phase.update(|phase| phase + 1)]),
			],
		),
		body,
	],
)

windows_page = |config| page_chrome(config, Ui.text("Each row is its own window."))

page = |config| page_chrome(config, scenario(config))

command = |caption, writes| Ui.button(caption, { on_press: Engine.does(writes) })

## Every row of the table, in the query's order.
rows = |template| Engine.table_view(
	cells.items,
	{ query: cells.query.signal(), plan: Bench.plan, window: Engine.const(Engine.every_row) },
	template,
)

item_label = |key, row| { key, value: row.signal() }.Signal.map(|{ key: index, value }| Bench.label(index, value))

ordered = || { table: cells.items.signal(), query: cells.query.signal() }.Signal.map(|{ table, query }| Bench.ordered(table, query))

scenario = |config| match config.scenario {
	Breadth => Ui.vstack(
		design.rows,
		[
			rows(|key, row| Ui.text(item_label(key, row))),
			rows(|key, row| Ui.button(item_label(key, row).map(|label| "Press ${label}"), { on_press: Engine.does([]) })),
		],
	)
	Depth => nest(config.size - 1)
	List => Ui.list_view(
		{
			label: "Rows",
			columns: [{ key: "item", heading: "Item" }, { key: "revision", heading: "Revision", width: Fixed(80) }],
			selected: Engine.const(NoSelection),
			on_select: Engine.does([]),
			visible_rows: 12,
		},
		ordered().map(
			|entries| {
				var $rows = List.with_capacity(entries.len())
				for entry in entries {
					$rows = $rows.append(
						Ui.list_row(
							{ key: entry.key.to_str() },
							[
								Ui.list_cell(Bench.label(entry.key, entry.row), {}),
								Ui.list_cell(entry.row.to_str(), {}),
							],
						),
					)
				}
				$rows
			},
		),
	)
	Grid => FluentDataGrid.signals_view({
		id: "cells",
		label: "Cells",
		controller: cells.grid,
		source: TableSource({
			table: cells.items,
			query: cells.query.signal(),
			plan: Bench.plan,
			row_key: U64.to_str,
		}),
		columns: [
			{
				key: "item",
				heading: "Item",
				width: Fill,
				cell: TextCell({ value: |key, row| item_label(key, row) }),
			},
			{
				key: "revision",
				heading: "Revision",
				width: Fixed(80),
				cell: TextCell({ value: |_, row| row.signal().map(U64.to_str) }),
			},
			{
				key: "double",
				heading: "Double",
				width: Fixed(80),
				cell: TextCell({ value: |_, row| row.signal().map(|value| (value * 2).to_str()) }),
			},
			{
				key: "parity",
				heading: "Parity",
				width: Fixed(80),
				cell: TextCell({ value: |_, row| row.signal().map(|value| if (value % 2 == 0) "even" else "odd") }),
			},
		],
		visible_rows: 12,
	})
	Tree => branches(
		Ui.tree_nodes(
			ordered().map(|entries| bench_tree_nodes(Bench.tree_order(entries))),
			{ shown: cells.shown.signal(), entries: ordered() }.Signal.map(|{ shown, entries }| if (shown) Bench.branches(entries) else Set.empty()),
		),
	)
	TreeTable => branches(
		Ui.tree_nodes(
			ordered().map(bench_tree_nodes),
			{ shown: cells.shown.signal(), entries: ordered() }.Signal.map(|{ shown, entries }| if (shown) Bench.branches(entries) else Set.empty()),
		),
	)
	Combo => options(Ui.options_s(ordered().map(|entries| entries.map(|entry| { key: entry.key.to_str(), label: Bench.label(entry.key, entry.row) }))))
	ComboTable => options(rows(|key, row| Ui.option(item_label(key, row), { key: key.map(U64.to_str) })))
	Churn => Engine.when(
		cells.shown.signal(),
		|| Ui.vstack(
			design.rows,
			[
				rows(
					|key, row| Ui.panel(
						design.row_panel,
						Ui.hstack(
							design.row,
							[
								Ui.text(item_label(key, row)),
								Ui.checkbox("Keep", { checked: row.signal().map(|value| value % 2 == 1), on_change: Engine.does([]) }),
							],
						),
					),
				),
			],
		),
		|| Ui.text("Rows hidden"),
	)
	Rate => Ui.vstack(
		design.rows,
		[
			Ui.text_with(cells.ticks.signal().map(|ticks| "Ticks: ${ticks.to_str()}"), design.ticker),
			Engine.watch(Engine.const({}), |_| [Clock.interval(100)], Engine.react(|_, _| [cells.ticks.update(|ticks| ticks + 1)])),
			rows(|key, row| Ui.text(item_label(key, row))),
		],
	)
	Appearance => Ui.vstack(
		design.rows,
		[
			rows(
				|key, row| Ui.hstack(
					design.row,
					[
						Ui.text(item_label(key, row)),
						Ui.button(key.map(|index| "Open ${index.to_str()}"), { on_press: Engine.does([]) }),
						Ui.checkbox(key.map(|index| "Pick ${index.to_str()}"), { checked: row.signal().map(|value| value % 2 == 1), on_change: Engine.does([]) }),
					],
				),
			),
		],
	)
	LongText => Ui.text_with(
		cells.items.signal().map(|table| "Revision ${Bench.revision(table, 0).to_str()}. ${Bench.words(config.size)}"),
		design.long_text,
	)
	PackagedFont => Ui.vstack(design.rows, [rows(|key, row| Ui.text_with(item_label(key, row), design.packaged))])
	MixedScript => Ui.vstack(
		design.rows,
		[rows(|key, row| Ui.text({ key, value: row.signal() }.Signal.map(|{ key: index, value }| Bench.mixed(index, value))))],
	)
	Images => Ui.vstack(
		design.rows,
		[
			rows(
				|key, row| Ui.image(
					row.signal().map(raster),
					{ description: Described({ label: key.map(|index| "Swatch ${index.to_str()}") }), width: 16, height: 16 },
				),
			),
		],
	)
	Shader => Ui.vstack(
		design.rows,
		[
			Ui.shader_view({
				description: Described({ label: "Bench shader" }),
				shader: Ui.asset("bench-shader"),
				width: 240,
				height: 12,
				parameters: cells.phase.signal().map(shader_parameters),
			}),
			rows(|key, row| Ui.text(item_label(key, row))),
		],
	)
	Effects => Ui.vstack(
		design.rows,
		[
			rows(
				|key, row| Ui.hstack(
					design.row,
					[
						Ui.text(item_label(key, row)),
						Engine.watch(
							Engine.const({}),
							|_| [Clock.interval(1000)],
							Engine.react_by(key, |index, _, _| [cells.items.update(|table| table.update(index, |value| value + 1))]),
						),
					],
				),
			),
		],
	)
	Windows => Ui.text("Each row is its own window.")
	CanvasFirstFrame => Engine.when(cells.shown.signal(), || line_canvas(config.size, ReadOnly), || Ui.text("Canvas hidden"))
	CanvasPan => line_canvas(
		config.size,
		Interactive({ pan: Pan(Unbounded), inertia: Bool.False, viewport: cells.viewport.signal(), on_viewport: Handle(Engine.handle(commit_viewport)) }),
	)
	CanvasRecolour => Ui.vstack(
		design.rows,
		[
			command("Recolour", [cells.phase.update(|phase| phase + 1)]),
			tile_canvas(config.size, ReadOnly, cells.phase.signal().map(|phase| Bench.tile_colors(config.size, phase))),
		],
	)
	CanvasHoverSweep => tile_canvas(config.size, Interactive({ on_mark: Handle(Engine.handle(|_| [])) }), Engine.const(Bench.tile_colors(config.size, 0)))

	# --- Virtualized DataGrid Scenarios ---
	VirtualGrid100k => virtual_summary_grid(config.size, Bool.False)
	StickyGridScroll => virtual_summary_grid(config.size, Bool.True)

	# --- Analytical Chart Scenarios ---
	Chart100kScatter => scatter_bench_canvas(config.size)
	Chart100kLineZoomX => line_zoom_x_bench_canvas(config.size)
	ChartCrosshairSweep => crosshair_sweep_bench()
	ChartCrosshairStep => crosshair_step_bench()
	ChartBrushDrag => brush_drag_bench_canvas(config.size)
	ChartThemeFlip => theme_flip_dashboard()
	ChartSelection => selection_bench(config.size)
	ChartExportPng2x => export_png_bench(config.size)

	# --- Spatial GeoMap Scenarios ---
	MapChoroplethPan => map_choropleth_bench(config.size)
	MapZoomScaleBar => map_scale_bar_bench(config.size)
	MapSymbolsAtlas => map_symbols_atlas_bench(config.size)
	MapFlowLines => map_flow_lines_bench(config.size)
	MapRectAndLasso => map_rect_lasso_bench(config.size)
	MapThemeAndHcFlip => map_theme_hc_bench(config.size)
	MapTableTwinSync => map_table_twin_bench(config.size)
}

# --- Virtual Grid Helpers ---

virtual_summary_grid = |size, with_summary| {
	summary_total = if (with_summary) Summary(Engine.const("Rows: ${Format.integer(size.to_i64_wrap(), {})}")) else NoSummary
	FluentDataGrid.signals_view({
		id: "virtual",
		label: Engine.const("Virtual cells"),
		controller: cells.virtual_grid,
		source: TableSource({
			table: cells.items,
			query: cells.query.signal(),
			plan: Bench.plan,
			row_key: U64.to_str,
		}),
		columns: [
			{
				key: "id",
				heading: "ID",
				width: Fixed(76),
				pin: PinLeft,
				numerals: Tabular,
				align: End,
				cell: TextCell({ value: |key, _| key.map(U64.to_str) }),
				summary: summary_total,
			},
			{
				key: "item",
				heading: "Item",
				width: Fixed(148),
				pin: PinLeft,
				cell: TextCell({ value: |key, row| item_label(key, row) }),
			},
			{
				key: "revision",
				heading: "Revision",
				width: Fixed(88),
				numerals: Tabular,
				align: End,
				cell: TextCell({ value: |_, row| row.signal().map(U64.to_str) }),
			},
			{
				key: "progress",
				heading: "Progress",
				width: Fixed(124),
				cell: CustomCell(
					|key, _| Ui.progress_bar(
						key.map(|k| Determinate({ completed: k % 100, total: 100 })),
						{ label: Engine.const("Row progress") },
					),
				),
			},
			{
				key: "active",
				heading: "Active",
				width: Fixed(82),
				cell: CustomCell(
					|key, _| Ui.checkbox(
						Engine.const("On"),
						{
							checked: key.map(|k| k % 2 == 0),
							on_change: Engine.does([]),
						},
					),
				),
			},
			{
				key: "bucket",
				heading: "Bucket",
				width: Fixed(90),
				numerals: Tabular,
				align: End,
				cell: TextCell({ value: |key, _| key.map(|k| (k % 16).to_str()) }),
			},
			{
				key: "score",
				heading: "Score",
				width: Fixed(90),
				numerals: Tabular,
				align: End,
				cell: TextCell({ value: |key, _| key.map(|k| ((k * 37) % 1000).to_str()) }),
			},
			{
				key: "tier",
				heading: "Tier",
				width: Fixed(88),
				cell: TextCell({ value: |key, _| key.map(|k| if (k % 3 == 0) "Gold" else if (k % 3 == 1) "Silver" else "Bronze") }),
			},
			{
				key: "region",
				heading: "Region",
				width: Fixed(104),
				cell: TextCell({ value: |key, _| key.map(|k| if (k % 2 == 0) "North" else "South") }),
			},
			{
				key: "status",
				heading: "Status",
				width: Fixed(96),
				pin: if (with_summary) PinRight else Unpinned,
				cell: TextCell({ value: |_, row| row.signal().map(|v| if (v % 2 == 0) "Ready" else "Updated") }),
			},
		],
		visible_rows: 16,
		density: Compact,
		row_striping: Bool.True,
		extra_attrs: [Engine.test_id("bench-virtual-grid")],
	})
}

# --- Analytical Chart Helpers ---

## The plan and positions stay fixed. Only the controlled key changes.
selection_bench = |size| {
	pts = Bench.scatter_points(size)
	marks = pts.x.map_with_index(|x, i| Viz.Mark.{ key: i.to_str(), label: "Point ${i.to_str()}", shape: Dot({ x, y: pts.y.get(i) ?? 0, r: 4 }) })
	plan = Viz.Plan.{ width: 1280, height: 720, title: "Linked points", marks }
	Engine.state(
		Entity("0"),
		|selected| {
			value = selected.signal()
			Ui.vstack(
				design.rows,
				[
					Ui.hstack(
						design.commands,
						[
							Ui.button("Select first", { on_press: selected.set_value(|_, _| Entity("0")) }),
							Ui.button("Select second", { on_press: selected.set_value(|_, _| Entity("1")) }),
							Ui.text(value.map(|v| "Selected ${Viz.key(v)}")),
						],
					),
					Viz.signals_view({ plan: Engine.const(plan), width: Fixed(640), height: Fixed(360), selection: Controlled({ value, on_change: selected.set_value(|_, v| v) }), test_id: "bench-canvas" }),
				],
			)
		},
	)
}

scatter_bench_canvas = |size| {
	pts = Bench.scatter_points(size)
	Canvas.view(
		{
			description: Described({ label: Engine.const("Scatter 100k benchmark") }),
			width: Fixed(640),
			height: Fixed(360),
			world: Engine.const(Canvas.world_rect(0.0, 0.0, 1280.0, 720.0)),
			fit: Fill,
			cache: AutoCache,
			test_id: "bench-canvas",
			interaction: Interactive({
				viewport: cells.viewport.signal(),
				on_viewport: Handle(Engine.handle(commit_viewport)),
				pan: Pan(Unbounded),
				zoom: Zoom({ min: 0.5, max: 16.0 }),
				inertia: Bool.False,
			}),
		},
		[
			{
				key: "scatter",
				kind: Symbols({
					symbol: Engine.const(InlineGeometry(Canvas.Geometry.unit_circle)),
					x: Engine.const(pts.x),
					y: Engine.const(pts.y),
					size: Same(Engine.const(4.0)),
					size_space: Screen,
				}),
				fill: PerMark(Engine.const(pts.fills)),
			},
		],
	)
}

line_zoom_x_bench_canvas = |size| {
	pts = Bench.time_series(size)
	viewport = cells.viewport.signal()
	n_f64 = size.max(1).to_f64()
	decimated = viewport.map(
		|v| {
			s = v.scale_x.max(0.000_001).to_f64()
			x0 = ((0.0 - v.tx.to_f64()) / s / 640.0 * n_f64).max(0.0)
			x1 = ((640.0 - v.tx.to_f64()) / s / 640.0 * n_f64).min(n_f64)
			kept = Charts.Core.decimate_visible(pts, x0, x1, 640, MinMax)
			{
				x: kept.map(|p| (p.x / n_f64 * 640.0).to_f32_wrap()),
				y: kept.map(|p| (320.0 - p.y.max(0.0).min(120.0) / 120.0 * 280.0).to_f32_wrap()),
			}
		},
	)
	clip_rect = Engine.const(ClipRect(Canvas.world_rect(0.0, 20.0, 640.0, 300.0)))
	Canvas.view(
		{
			description: Described({ label: Engine.const("Line zoom X benchmark") }),
			width: Fixed(640),
			height: Fixed(320),
			world: Engine.const(Canvas.world_rect(0.0, 0.0, 640.0, 320.0)),
			fit: Fill,
			test_id: "bench-canvas",
			interaction: Interactive({
				viewport,
				on_viewport: Handle(Engine.handle(commit_viewport)),
				pan: Pan(ClampToWorld),
				pan_axis: X,
				zoom: Zoom({ min: 1.0, max: 64.0 }),
				zoom_axis: X,
				wheel: CtrlWheelZooms,
				inertia: Bool.False,
			}),
		},
		[
			{
				key: "trace",
				kind: Lines({
					x: decimated.map(|d| d.x),
					y: decimated.map(|d| d.y),
					runs: decimated.map(|d| [d.x.len().to_u32_wrap()]),
				}),
				stroke: Same(Engine.const(Token("@viz.5"))),
				stroke_width: Same(Engine.const(1.5)),
				clip: Clip(clip_rect),
			},
		],
	)
}

## Drive the shared overlay explicitly. Pointer sweeps can stay entirely in
## the host cache, while this case must move a line and four markers.
crosshair_step_bench = || {
	frame = Charts.Core.PlotFrame.compute({ width: 640, height: 300 })
	project_x = |x| frame.plot.x + x.to_f32_wrap() * frame.plot.w / 59
	project_y = |y| frame.plot.y + (1 - y.to_f32_wrap() / 100) * frame.plot.h
	series = Bench.crosshair_series
	traces = series.map(
		|s| Canvas.Layer.{
			key: s.key,
			kind: Lines({ x: Engine.const(s.points.map(|p| project_x(p.x))), y: Engine.const(s.points.map(|p| project_y(p.y))), runs: Engine.const([60]) }),
			stroke: Same(Engine.const(Token(s.token))),
			stroke_width: Same(Engine.const(1.5)),
		},
	)
	state = cells.crosshair.signal()
	selected = |index| {
		x = index.to_f64()
		y = series.first().map_ok(|s| s.points.get(index).map_ok(|p| p.y) ?? 0) ?? 0
		ActiveCrosshair(Charts.Core.CrosshairPoint.{ x_world: x, y_world: y, x_dip: project_x(x), y_dip: project_y(y), snapped_x: x, snapped_index: index })
	}
	markers = state.map(
		|st| match st {
			NoCrosshair => []
			ActiveCrosshair(pt) => series.keep_oks(|s| s.points.get(pt.snapped_index).map_ok(|p| { y_dip: project_y(p.y), token: s.token }))
		},
	)
	label = state.map(
		|st| match st {
			NoCrosshair => "No crosshair"
			ActiveCrosshair(pt) => "Crosshair at ${pt.snapped_index.to_str()}"
		},
	)
	Ui.vstack(
		design.rows,
		[
			Ui.hstack(
				design.commands,
				[
					command("Tick 15", [cells.crosshair.set(selected(15))]),
					command("Tick 45", [cells.crosshair.set(selected(45))]),
					command("Clear crosshair", [cells.crosshair.set(NoCrosshair)]),
					Ui.text(label),
				],
			),
			Canvas.view({ description: Described({ label: Engine.const("Controlled crosshair") }), width: Fixed(640), height: Fixed(300), world: Engine.const(Canvas.world_rect(0, 0, 640, 300)), fit: Fill, cache: AutoCache, test_id: "bench-canvas" }, traces.concat(Charts.Core.crosshair_layers(frame, state, markers))),
		],
	)
}

crosshair_sweep_bench = || Charts.line_chart({
	series: Engine.const(Bench.crosshair_series),
	description: Described({ label: Engine.const("Crosshair sweep benchmark") }),
	width: Fixed(640),
	height: Fixed(300),
	x_title: "Tick",
	y_title: "Value",
	behavior: {
		tooltip: CrosshairTooltip,
		crosshair: SharedCrosshair({
			value: cells.crosshair.signal(),
			on_change: Engine.handle(|next| [cells.crosshair.set(next)]),
		}),
		test_id: "bench-canvas",
	},
})

brush_drag_bench_canvas = |size| {
	pts = Bench.time_series(size)
	decimated = Charts.Core.decimate_min_max(pts, 640)
	n_f64 = size.max(1).to_f64()
	xs = decimated.map(|p| (p.x / n_f64 * 640.0).to_f32_wrap())
	ys = decimated.map(|p| (300.0 - p.y.max(0.0).min(120.0) / 120.0 * 260.0).to_f32_wrap())
	Ui.vstack(
		design.rows,
		[
			Canvas.view(
				{
					description: Described({ label: Engine.const("Brush drag benchmark") }),
					width: Fixed(640),
					height: Fixed(300),
					world: Engine.const(Canvas.world_rect(0.0, 0.0, 640.0, 300.0)),
					fit: Fill,
					cache: AutoCache,
					test_id: "bench-canvas",
					interaction: Interactive({
						drag: DragPan,
						shift_brush: ShiftBrush(BrushX),
						on_brush: Handle(
							Engine.handle(
								|ev| match ev {
									Ok(b) => [cells.brush.update(|cur| Charts.Core.step_brush(cur, b))]
									Err(_) => []
								},
							),
						),
					}),
				},
				[
					{
						key: "series",
						kind: Lines({ x: Engine.const(xs), y: Engine.const(ys), runs: Engine.const([xs.len().to_u32_wrap()]) }),
						stroke: Same(Engine.const(Token("@viz.5"))),
						stroke_width: Same(Engine.const(1.5)),
					},
				],
			),
			Engine.element(
				"prim-text",
				[
					Engine.test_id("bench-brush-state"),
					Engine.attr("color", "@text.secondary"),
					Engine.attr("text-style", "caption"),
				],
				[
					Engine.text_s(
						cells.brush.signal().map(
							|b| match b {
								NoBrush => "none"
								Brushing(_) => "brushing"
								Brushed(_) => "brushed"
							},
						),
					),
				],
			),
		],
	)
}

theme_flip_dashboard = || {
	bar_cats = ["Q1", "Q2", "Q3", "Q4"]
	bar_series = [Charts.BarSeries.{ key: "rev", label: "Rev", values: [42.0, 58.0, 51.0, 67.0], token: "@viz.5" }]
	hist_vals = (0.U64).until(48).fold([], |acc, i| acc.append(10.0 + ((i * 29) % 40).to_f64()))
	scatter_s = [
		Charts.ScatterSeries.{
			key: "pts",
			label: "Pts",
			points: (0.U64).until(24).fold([], |acc, i| acc.append(Charts.ScatterPoint.{ x: i.to_f64(), y: 12.0 + ((i * 19) % 30).to_f64() })),
			token: "@viz.3",
		},
	]
	Ui.vstack(
		{ spacing: 6, align: Stretch },
		[
			Ui.hstack(
				{ spacing: 6, align: Stretch },
				[
					Charts.line_chart({
						series: Engine.const(Bench.crosshair_series),
						description: Described({ label: Engine.const("Dash line") }),
						width: Fixed(260),
						height: Fixed(130),
						behavior: { tooltip: NoTooltip },
					}),
					Charts.area_chart({
						series: Engine.const(Bench.crosshair_series.take_first(2)),
						description: Described({ label: Engine.const("Dash area") }),
						width: Fixed(260),
						height: Fixed(130),
						stack: StackedArea,
						behavior: { tooltip: NoTooltip },
					}),
					Charts.bar_chart({
						categories: Engine.const(bar_cats),
						series: Engine.const(bar_series),
						description: Described({ label: Engine.const("Dash bar") }),
						width: Fixed(260),
						height: Fixed(130),
						behavior: { tooltip: NoTooltip },
					}),
				],
			),
			Ui.hstack(
				{ spacing: 6, align: Stretch },
				[
					Charts.histogram({
						values: Engine.const(hist_vals),
						description: Described({ label: Engine.const("Dash hist") }),
						width: Fixed(260),
						height: Fixed(130),
						behavior: { tooltip: NoTooltip },
					}),
					Charts.scatter_plot({
						series: Engine.const(scatter_s),
						description: Described({ label: Engine.const("Dash scatter") }),
						width: Fixed(260),
						height: Fixed(130),
						behavior: { tooltip: NoTooltip },
					}),
					Charts.heatmap_matrix({
						x_labels: Engine.const(["A", "B", "C"]),
						y_labels: Engine.const(["R1", "R2", "R3"]),
						cells: Engine.const([[10.0, 40.0, 80.0], [30.0, 70.0, 20.0], [90.0, 50.0, 60.0]]),
						description: Described({ label: Engine.const("Dash heatmap") }),
						width: Fixed(260),
						height: Fixed(130),
						behavior: { tooltip: NoTooltip },
					}),
				],
			),
		],
	)
}

export_png_bench = |size| {
	pts = Bench.scatter_points(size.min(10_000))
	Ui.vstack(
		design.rows,
		[
			Engine.watch(
				cells.export_seq.signal(),
				|seq| if seq > 0 {
					[Canvas.export_png({ reference: "bench-export-chart", scale: 2.0 })]
				} else {
					[]
				},
				Engine.react(
					|_, res| match res {
						Ok(bytes) if !bytes.is_empty() => [cells.export_status.set("png-ok")]
						Ok(_) => [cells.export_status.set("png-empty")]
						Err(_) => [cells.export_status.set("png-err")]
					},
				),
			),
			Ui.hstack(
				design.commands,
				[
					command("Export PNG 2x", [cells.export_seq.update(|n| n + 1)]),
					Engine.element(
						"prim-text",
						[
							Engine.test_id("bench-export-status"),
							Engine.attr("color", "@text.secondary"),
							Engine.attr("text-style", "caption"),
						],
						[Engine.text_s(cells.export_status.signal())],
					),
				],
			),
			Canvas.view(
				{
					description: Described({ label: Engine.const("Export PNG 2x benchmark") }),
					width: Fixed(640),
					height: Fixed(360),
					world: Engine.const(Canvas.world_rect(0.0, 0.0, 1280.0, 720.0)),
					fit: Fill,
					reference: "bench-export-chart",
					test_id: "bench-canvas",
				},
				[
					{
						key: "points",
						kind: Symbols({
							symbol: Engine.const(InlineGeometry(Canvas.Geometry.unit_circle)),
							x: Engine.const(pts.x),
							y: Engine.const(pts.y),
							size: Same(Engine.const(5.0)),
							size_space: Screen,
						}),
						fill: PerMark(Engine.const(pts.fills)),
					},
				],
			),
		],
	)
}

# --- Spatial GeoMap Helpers ---

map_choropleth_bench = |size| {
	side = Bench.columns(size).to_f32()
	geom = match Canvas.Geometry.build(Bench.tiles(size)) {
		Ok(g) => InlineGeometry(g)
		Err(_) => NoGeometry
	}
	GeoMap.map({
		description: Described({ label: Engine.const("Choropleth pan benchmark") }),
		world: Engine.const(Canvas.world_rect(0.0, 0.0, side, side)),
		width: Fixed(640),
		height: Fixed(400),
		y_axis: YDown,
		viewport: cells.viewport.signal(),
		on_viewport: Engine.handle(commit_viewport),
		zoom_range: { min: 1.0, max: 32.0 },
		wheel: WheelZooms,
		show_zoom_controls: Bool.False,
		test_id: "bench-canvas",
		layers: [
			BaseOutline({ key: "base", geometry: Engine.const(geom) }),
			Choropleth({
				key: "regions",
				geometry: Engine.const(geom),
				values: Engine.const(Bench.tile_values(size)),
				classify: Quantile(6),
				palette: ViridisLight,
			}),
		],
	})
}

map_scale_bar_bench = |size| {
	side = Bench.columns(size).to_f32()
	geom = match Canvas.Geometry.build(Bench.tiles(size)) {
		Ok(g) => InlineGeometry(g)
		Err(_) => NoGeometry
	}
	GeoMap.map({
		description: Described({ label: Engine.const("Scale bar zoom benchmark") }),
		world: Engine.const(Canvas.world_rect(0.0, 0.0, side, side)),
		width: Fixed(640),
		height: Fixed(400),
		y_axis: YDown,
		viewport: cells.viewport.signal(),
		on_viewport: Engine.handle(commit_viewport),
		zoom_range: { min: 1.0, max: 64.0 },
		wheel: WheelZooms,
		scale_bar: ScaleBar({
			meters_per_world_unit: 500.0,
			units: Metric,
			anchor: BottomRight,
		}),
		test_id: "bench-canvas",
		layers: [
			BaseOutline({ key: "base", geometry: Engine.const(geom) }),
			Choropleth({
				key: "regions",
				geometry: Engine.const(geom),
				values: Engine.const(Bench.tile_values(size)),
				classify: Quantile(6),
				palette: ViridisLight,
			}),
		],
	})
}

map_symbols_atlas_bench = |size| {
	cloud = Bench.symbol_cloud(size)
	GeoMap.map({
		description: Described({ label: Engine.const("Symbols atlas benchmark") }),
		world: Engine.const(Canvas.world_rect(0.0, 0.0, 1000.0, 600.0)),
		width: Fixed(640),
		height: Fixed(380),
		y_axis: YDown,
		viewport: cells.viewport.signal(),
		on_viewport: Engine.handle(commit_viewport),
		zoom_range: { min: 1.0, max: 32.0 },
		show_zoom_controls: Bool.False,
		test_id: "bench-canvas",
		layers: [
			ProportionalSymbols({
				key: "atlas-symbols",
				symbol_atlas: Engine.const(InlineGeometry(Bench.symbol_atlas)),
				symbol_index: PerMark(Engine.const(cloud.glyph_indices)),
				x: Engine.const(cloud.x),
				y: Engine.const(cloud.y),
				values: Engine.const(cloud.values),
				max_radius_dip: 8.0,
				min_radius_dip: 2.5,
				fill: Same(Engine.const(Token("@viz.5"))),
			}),
		],
	})
}

map_flow_lines_bench = |size| GeoMap.map({
	description: Described({ label: Engine.const("Flow lines benchmark") }),
	world: Engine.const(Canvas.world_rect(0.0, 0.0, 1000.0, 600.0)),
	width: Fixed(640),
	height: Fixed(380),
	y_axis: YDown,
	viewport: cells.viewport.signal(),
	on_viewport: Engine.handle(commit_viewport),
	zoom_range: { min: 1.0, max: 32.0 },
	show_zoom_controls: Bool.False,
	test_id: "bench-canvas",
	layers: [
		FlowLines({
			key: "flows",
			flows: Engine.const(Bench.flow_corridors(size)),
			curve_offset_ratio: 0.2,
			width_range_dip: (1.2, 10.0),
			show_arrowheads: Bool.True,
		}),
	],
})

map_rect_lasso_bench = |size| {
	side = Bench.columns(size).to_f32()
	geom = match Canvas.Geometry.build(Bench.tiles(size)) {
		Ok(g) => InlineGeometry(g)
		Err(_) => NoGeometry
	}
	Ui.vstack(
		design.rows,
		[
			Engine.element(
				"prim-text",
				[
					Engine.test_id("bench-map-gesture"),
					Engine.attr("color", "@text.secondary"),
					Engine.attr("text-style", "caption"),
				],
				[Engine.text_s(cells.map_gesture.signal())],
			),
			GeoMap.map({
				description: Described({ label: Engine.const("Rect and lasso benchmark") }),
				world: Engine.const(Canvas.world_rect(0.0, 0.0, side, side)),
				width: Fixed(640),
				height: Fixed(380),
				y_axis: YDown,
				viewport: cells.viewport.signal(),
				on_viewport: Engine.handle(commit_viewport),
				zoom_range: { min: 1.0, max: 32.0 },
				show_zoom_controls: Bool.False,
				test_id: "bench-canvas",
				selection_gestures: RectAndLasso({
					on_rect: Engine.handle(
						|ev| match ev {
							RectEnd(_) => [cells.map_gesture.set("rect-end")]
							_ => []
						},
					),
					on_lasso: Engine.handle(
						|ev| match ev {
							LassoEnd(_) => [cells.map_gesture.set("lasso-end")]
							_ => []
						},
					),
				}),
				layers: [
					Choropleth({
						key: "regions",
						geometry: Engine.const(geom),
						values: Engine.const(Bench.tile_values(size)),
						classify: Quantile(6),
						palette: ViridisLight,
					}),
				],
			}),
		],
	)
}

map_theme_hc_bench = |size| {
	side = Bench.columns(size).to_f32()
	geom = match Canvas.Geometry.build(Bench.tiles(size)) {
		Ok(g) => InlineGeometry(g)
		Err(_) => NoGeometry
	}
	Ui.vstack(
		design.rows,
		[
			command("Toggle HC", [cells.high_contrast.update(|hc| !hc)]),
			GeoMap.map({
				description: Described({ label: Engine.const("Map theme and HC flip benchmark") }),
				world: Engine.const(Canvas.world_rect(0.0, 0.0, side, side)),
				width: Fixed(640),
				height: Fixed(380),
				y_axis: YDown,
				viewport: cells.viewport.signal(),
				on_viewport: Engine.handle(commit_viewport),
				high_contrast: cells.high_contrast.signal(),
				scale_bar: ScaleBar({ meters_per_world_unit: 250.0, units: Metric }),
				test_id: "bench-canvas",
				layers: [
					BaseOutline({ key: "base", geometry: Engine.const(geom) }),
					Choropleth({
						key: "regions",
						geometry: Engine.const(geom),
						values: Engine.const(Bench.tile_values(size)),
						classify: Quantile(6),
						palette: ViridisLight,
					}),
					FlowLines({
						key: "flows",
						flows: Engine.const(Bench.flow_corridors(size.min(24))),
					}),
				],
			}),
		],
	)
}

map_table_twin_bench = |size| {
	poly_count = size.min(400)
	side = Bench.columns(poly_count).to_f32()
	geom = match Canvas.Geometry.build(Bench.tiles(poly_count)) {
		Ok(g) => InlineGeometry(g)
		Err(_) => NoGeometry
	}
	cols = Bench.table_twin_columns(size)
	selected_ids_u32 = cells.map_selected.signal().map(
		|sel| match sel {
			Selected(key) => match U32.from_str(key) {
				Ok(id) => [id]
				Err(_) => []
			}
			NoSelection => []
		},
	)
	GeoMap.map({
		description: Described({ label: Engine.const("Map table twin benchmark") }),
		world: Engine.const(Canvas.world_rect(0.0, 0.0, side, side)),
		height: Fixed(420),
		y_axis: YDown,
		viewport: cells.viewport.signal(),
		on_viewport: Engine.handle(commit_viewport),
		zoom_range: { min: 1.0, max: 32.0 },
		reference: "bench-map-twin",
		test_id: "bench-canvas",
		layers: [
			Choropleth({
				key: "regions",
				geometry: Engine.const(geom),
				values: Engine.const(Bench.tile_values(poly_count)),
				classify: Quantile(6),
				palette: ViridisLight,
			}),
			SelectionHighlight({
				key: "selected",
				geometry: Engine.const(geom),
				selected_ids: selected_ids_u32,
			}),
		],
		table_twin: SplitTableTwin({
			orientation: BesideCanvas,
			initial_map_dip: 380,
			min_map_dip: 240,
			min_table_dip: 220,
			table: {
				label: Engine.const("Map twin rows"),
				columns: [
					{ key: "name", heading: "Region", values: Engine.const(cols.names), width: Fixed(130) },
					{ key: "metric", heading: "Metric", values: Engine.const(cols.metrics), width: Fixed(90), align: End, numerals: Tabular },
				],
				ids: Ids(Engine.const(cols.ids)),
				selected: cells.map_selected.signal(),
				on_select: Engine.handle(|sel| [cells.map_selected.set(sel)]),
				visible_rows: 12,
				density: Compact,
			},
		}),
	})
}

## Fixed-size canvases so a sweep at any size draws the same pixels.
line_canvas = |size, interaction| {
	{ x, y, runs } = Bench.polylines(size)
	(width, height) = Bench.polyline_extent(size)
	Canvas.view(
		{
			description: Described({ label: Engine.const("Bench lines") }),
			width: Fixed(480),
			height: Fixed(320),
			world: Engine.const(Canvas.world_rect(0, 0, width, height)),
			fit: Fill,
			interaction,
			test_id: "bench-canvas",
		},
		[
			{
				key: "lines",
				kind: Lines({ x: Engine.const(x), y: Engine.const(y), runs: Engine.const(runs) }),
				stroke: Same(Engine.const(Color(Canvas.rgb(0, 103, 192)))),
			},
		],
	)
}

tile_canvas = |size, interaction, colors| {
	side = Bench.columns(size).to_f32()
	geometry = match Canvas.Geometry.build(Bench.tiles(size)) {
		Ok(tiles) => InlineGeometry(tiles)
		Err(_) => NoGeometry
	}
	Canvas.view(
		{
			description: Described({ label: Engine.const("Bench tiles") }),
			width: Fixed(480),
			height: Fixed(320),
			world: Engine.const(Canvas.world_rect(0, 0, side, side)),
			interaction,
			test_id: "bench-canvas",
		},
		[
			{
				key: "tiles",
				kind: Shapes(Engine.const(geometry)),
				fill: PerMark(colors),
				hover: Hover(Engine.const({ fill: Color(Canvas.rgb(0, 0, 0)) })),
				pick: PickFill,
			},
		],
	)
}

## Keep the viewport a pan ends on, so the next pan starts there.
commit_viewport : Try(Canvas.ViewportChange, Canvas.ViewportDecodeError) -> List(_)
commit_viewport = |reported| match reported {
	Ok(change) if change.phase == End => [cells.viewport.update(|_| change.viewport)]
	_ => []
}

## The tree scenarios' tree view, over the List form's nodes or the table's.
branches = |nodes| Ui.tree_view(
	{
		label: "Branches",
		selected: Engine.const(NoSelection),
		on_select: Engine.does([]),
		on_expand: Engine.does([]),
		visible_rows: 12,
	},
	nodes,
)

bench_tree_nodes : List({ key : U64, row : U64 }) -> List(Ui.TreeNode)
bench_tree_nodes = |entries| {
	var $out = List.with_capacity(entries.len())
	for entry in entries {
		$out = $out.append(Bench.tree_node(entry))
	}
	$out
}

## The combo scenarios' combo box.
options = |choices| Ui.combo_box({ label: "Options", selected: Engine.const(NoSelection), on_select: Engine.does([]) }, choices)

## Levels alternate a row and a padded column, with the leaf at level zero.
nest = |level| {
	label = Ui.text(cells.items.signal().map(|table| Bench.label(level, Bench.revision(table, level))))
	if level == 0 {
		Ui.panel(design.level, label)
	} else if level % 2 == 0 {
		Ui.hstack(design.level_stack, [label, nest(level - 1)])
	} else {
		Ui.panel(design.level, Ui.vstack(design.level_stack, [label, nest(level - 1)]))
	}
}

raster : U64 -> Ui.ImageSource
raster = |value| match Ui.raster({ width: 4, height: 4, rgba: Bench.pixels(value) }) {
	Ok(image) => RasterImage(image)
	Err(_) => NoImage
}

## The workers example's meter shader, filled to a fraction that moves with each frame.
shader_parameters : U64 -> List(Ui.ShaderParameter)
shader_parameters = |phase| [
	{ name: "mismatch", value: (phase % 10).to_f32() / 10.F32 },
	{ name: "fill_red", value: 0.2 },
	{ name: "fill_green", value: 0.4 },
	{ name: "fill_blue", value: 0.8 },
	{ name: "track_opacity", value: 0.25 },
]

expect Program.mounts(main) > 0
