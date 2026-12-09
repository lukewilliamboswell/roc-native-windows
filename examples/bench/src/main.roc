app [main, native] { pf: platform "../../../platform/main.roc" }

import Bench exposing [Config]
import BenchStyle
import pf.Engine exposing [Elem, Signal]
import pf.Win

## One app per benchmark scenario. Boot storage picks the scenario and its
## size, and every scenario shares the commands that change its rows.
main : Engine.Program(_)
main = Engine.program_store(
	{ storage_keys: [Bench.scenario_key, Bench.size_key], max_inflight: 1_000_000 },
	|boot| store.with_initial(cells.items, Bench.items(Bench.row_count(Bench.from_boot(boot)))),
	|boot| view(Bench.from_boot(boot)),
)

native = Win.Features.use([Win.Features.image_codecs, Win.Features.direct3d, Win.Features.grid])

store = Engine.store(
	BenchRoom,
	{
		items: Engine.table(Engine.Table.empty({})),
		query: Engine.cell({ reverse: Bool.False, evens: Bool.False }),
		shown: Engine.cell(Bool.True),
		dark: Engine.cell(Bool.False),
		phase: Engine.cell(0.U64),
		ticks: Engine.cell(0.U64),
		viewport: Engine.cell(Win.Ui.viewport_rest),
	}.Engine.Cells,
)

cells = store.cells()

design = BenchStyle.{}

view : Config -> Elem(Engine.StoreRoot(_))
view = |config| match config.scenario {
	Windows => Win.Ui.windows(
		rows(
			|key, row| Win.Ui.window(
				{
					appearance: appearance(),
					title: key.map(|index| if (index == 0) Title("Bench") else Title("Window ${index.to_str()}")),
					startup: { size: Size({ width: 320, height: 200 }) },
					close: Handle(Engine.handle_by(key, |index, _| [cells.items.update(|table| table.remove(index))])),
				},
				Engine.when(key.map(|index| index == 0), || page(config), || Win.Ui.text(item_label(key, row))),
			),
		),
	)
	_ => Win.Ui.window({ appearance: appearance(), title: Engine.const(Title("Bench")) }, page(config))
}

appearance = || cells.dark.signal().map(|dark| Win.Ui.AppearanceProps.{ scheme: if (dark) Dark else Light })

page = |config| Win.Ui.vstack(
	design.page,
	[
		Win.Ui.text_with(Engine.const("${Bench.name(config.scenario)}: ${config.size.to_str()}"), design.title),
		Win.Ui.hstack(
			design.commands,
			[
				command("Change one", [cells.items.update(Bench.change_one)]),
				command("Change tenth", [cells.items.update(Bench.change_tenth)]),
				command("Change all", [cells.items.update(Bench.change_all)]),
				command("Reorder", [cells.query.update(|query| { ..query, reverse: !query.reverse })]),
				command("Filter", [cells.query.update(|query| { ..query, evens: !query.evens })]),
			],
		),
		Win.Ui.hstack(
			design.commands,
			[
				command("Toggle", [cells.shown.update(|shown| !shown)]),
				command("Switch appearance", [cells.dark.update(|dark| !dark)]),
				command("Advance shader", [cells.phase.update(|phase| phase + 1)]),
			],
		),
		scenario(config),
	],
)

command = |caption, writes| Win.Ui.button(caption, { on_press: Engine.does(writes) })

## Every row of the table, in the query's order.
rows = |template| Engine.table_view(
	cells.items,
	{ query: cells.query.signal(), plan: Bench.plan, window: Engine.const(Engine.every_row) },
	template,
)

item_label = |key, row| { key, value: row.signal() }.Signal.map(|{ key: index, value }| Bench.label(index, value))

ordered = || { table: cells.items.signal(), query: cells.query.signal() }.Signal.map(|{ table, query }| Bench.ordered(table, query))

scenario = |config| match config.scenario {
	Breadth => Win.Ui.vstack(
		design.rows,
		[
			rows(|key, row| Win.Ui.text(item_label(key, row))),
			rows(|key, row| Win.Ui.button(item_label(key, row).map(|label| "Press ${label}"), { on_press: Engine.does([]) })),
		],
	)
	Depth => nest(config.size - 1)
	List => Win.Ui.list_view(
		{
			label: "Rows",
			columns: [{ key: "item", heading: "Item" }, { key: "revision", heading: "Revision", width: Fixed(80) }],
			selected: Engine.const(NoSelection),
			on_select: Engine.does([]),
			visible_rows: 12,
		},
		[
			rows(
				|key, row| Win.Ui.list_row(
					{ key: key.map(U64.to_str) },
					[
						Win.Ui.list_cell(item_label(key, row), { column: "item" }),
						Win.Ui.list_cell(row.signal().map(U64.to_str), { column: "revision" }),
					],
				),
			),
		],
	)
	Grid => Win.Ui.data_grid(
		{
			label: "Cells",
			columns: [
				{ key: "item", heading: "Item" },
				{ key: "revision", heading: "Revision", width: Fixed(80) },
				{ key: "double", heading: "Double", width: Fixed(80) },
				{ key: "parity", heading: "Parity", width: Fixed(80) },
			],
			visible_rows: 12,
		},
		rows(
			|key, row| Win.Ui.grid_row([
				Win.Ui.grid_cell(item_label(key, row), { column: "item" }),
				Win.Ui.grid_cell(row.signal().map(U64.to_str), { column: "revision" }),
				Win.Ui.grid_cell(row.signal().map(|value| (value * 2).to_str()), { column: "double" }),
				Win.Ui.grid_cell(row.signal().map(|value| if (value % 2 == 0) "even" else "odd"), { column: "parity" }),
			]),
		),
	)
	Tree => branches(
		Win.Ui.tree_nodes(
			ordered().map(|entries| Bench.tree_order(entries).map(Bench.tree_node)),
			{ shown: cells.shown.signal(), entries: ordered() }.Signal.map(|{ shown, entries }| if (shown) Bench.branches(entries) else Set.empty()),
		),
	)
	TreeTable => branches(
		rows(
			|key, row| Win.Ui.tree_node(
				item_label(key, row),
				{
					key: key.map(U64.to_str),
					parent: key.map(Bench.parent),
					expanded: { key, shown: cells.shown.signal() }.Signal.map(|{ key: index, shown }| shown and Bench.is_branch(index)),
				},
			),
		),
	)
	Combo => options(Win.Ui.options_s(ordered().map(|entries| entries.map(|entry| { key: entry.key.to_str(), label: Bench.label(entry.key, entry.row) }))))
	ComboTable => options(rows(|key, row| Win.Ui.option(item_label(key, row), { key: key.map(U64.to_str) })))
	Churn => Engine.when(
		cells.shown.signal(),
		|| Win.Ui.vstack(
			design.rows,
			[
				rows(
					|key, row| Win.Ui.panel(
						design.row_panel,
						Win.Ui.hstack(
							design.row,
							[
								Win.Ui.text(item_label(key, row)),
								Win.Ui.checkbox("Keep", { checked: row.signal().map(|value| value % 2 == 1), on_change: Engine.does([]) }),
							],
						),
					),
				),
			],
		),
		|| Win.Ui.text("Rows hidden"),
	)
	Rate => Win.Ui.vstack(
		design.rows,
		[
			Win.Ui.text_with(cells.ticks.signal().map(|ticks| "Ticks: ${ticks.to_str()}"), design.ticker),
			Engine.watch(Engine.const({}), |_| [Engine.interval(100)], Engine.react(|_, _| [cells.ticks.update(|ticks| ticks + 1)])),
			rows(|key, row| Win.Ui.text(item_label(key, row))),
		],
	)
	Appearance => Win.Ui.vstack(
		design.rows,
		[
			rows(
				|key, row| Win.Ui.hstack(
					design.row,
					[
						Win.Ui.text(item_label(key, row)),
						Win.Ui.button(key.map(|index| "Open ${index.to_str()}"), { on_press: Engine.does([]) }),
						Win.Ui.checkbox(key.map(|index| "Pick ${index.to_str()}"), { checked: row.signal().map(|value| value % 2 == 1), on_change: Engine.does([]) }),
					],
				),
			),
		],
	)
	LongText => Win.Ui.text_with(
		cells.items.signal().map(|table| "Revision ${Bench.revision(table, 0).to_str()}. ${Bench.words(config.size)}"),
		design.long_text,
	)
	PackagedFont => Win.Ui.vstack(design.rows, [rows(|key, row| Win.Ui.text_with(item_label(key, row), design.packaged))])
	MixedScript => Win.Ui.vstack(
		design.rows,
		[rows(|key, row| Win.Ui.text({ key, value: row.signal() }.Signal.map(|{ key: index, value }| Bench.mixed(index, value))))],
	)
	Images => Win.Ui.vstack(
		design.rows,
		[
			rows(
				|key, row| Win.Ui.image(
					row.signal().map(raster),
					{ description: Described({ label: key.map(|index| "Swatch ${index.to_str()}") }), width: 16, height: 16 },
				),
			),
		],
	)
	Shader => Win.Ui.vstack(
		design.rows,
		[
			Win.Ui.shader_view({
				description: Described({ label: "Bench shader" }),
				shader: Win.asset("bench-shader"),
				width: 240,
				height: 12,
				parameters: cells.phase.signal().map(shader_parameters),
			}),
			rows(|key, row| Win.Ui.text(item_label(key, row))),
		],
	)
	Effects => Win.Ui.vstack(
		design.rows,
		[
			rows(
				|key, row| Win.Ui.hstack(
					design.row,
					[
						Win.Ui.text(item_label(key, row)),
						Engine.watch(
							Engine.const({}),
							|_| [Engine.interval(1000)],
							Engine.react_by(key, |index, _, _| [cells.items.update(|table| table.update(index, |value| value + 1))]),
						),
					],
				),
			),
		],
	)
	Windows => Win.Ui.text("Each row is its own window.")
	CanvasFirstFrame => Engine.when(cells.shown.signal(), || line_canvas(config.size, ReadOnly), || Win.Ui.text("Canvas hidden"))
	CanvasPan => line_canvas(
		config.size,
		Interactive({ pan: Pan(Unbounded), inertia: Bool.False, viewport: cells.viewport.signal(), on_viewport: Handle(Engine.handle(commit_viewport)) }),
	)
	CanvasRecolour => Win.Ui.vstack(
		design.rows,
		[
			command("Recolour", [cells.phase.update(|phase| phase + 1)]),
			tile_canvas(config.size, ReadOnly, cells.phase.signal().map(|phase| Bench.tile_colors(config.size, phase))),
		],
	)
	CanvasHoverSweep => tile_canvas(config.size, Interactive({ on_mark: Handle(Engine.handle(|_| [])) }), Engine.const(Bench.tile_colors(config.size, 0)))
}

## Fixed-size canvases so a sweep at any size draws the same pixels.
line_canvas = |size, interaction| {
	{ x, y, runs } = Bench.polylines(size)
	(width, height) = Bench.polyline_extent(size)
	Win.Ui.canvas(
		{
			description: Described({ label: Engine.const("Bench lines") }),
			width: Fixed(480),
			height: Fixed(320),
			world: Engine.const(Win.Ui.world_rect(0, 0, width, height)),
			fit: Fill,
			interaction,
			test_id: "bench-canvas",
		},
		[
			{
				key: "lines",
				kind: Lines({ x: Engine.const(x), y: Engine.const(y), runs: Engine.const(runs) }),
				stroke: Same(Engine.const(Color(Win.Ui.rgb(0, 103, 192)))),
			},
		],
	)
}

tile_canvas = |size, interaction, colors| {
	side = Bench.columns(size).to_f32()
	geometry = match Win.Ui.geometry(Bench.tiles(size)) {
		Ok(tiles) => InlineGeometry(tiles)
		Err(_) => NoGeometry
	}
	Win.Ui.canvas(
		{
			description: Described({ label: Engine.const("Bench tiles") }),
			width: Fixed(480),
			height: Fixed(320),
			world: Engine.const(Win.Ui.world_rect(0, 0, side, side)),
			interaction,
			test_id: "bench-canvas",
		},
		[
			{
				key: "tiles",
				kind: Shapes(Engine.const(geometry)),
				fill: PerMark(colors),
				hover: Engine.const({ fill: Color(Win.Ui.rgb(0, 0, 0)) }),
				pick: PickFill,
			},
		],
	)
}

## Keep the viewport a pan ends on, so the next pan starts there.
commit_viewport : Try(Win.Ui.ViewportChange, Win.Ui.ViewportDecodeError) -> List(_)
commit_viewport = |reported| match reported {
	Ok(change) if change.phase == End => [cells.viewport.update(|_| change.viewport)]
	_ => []
}

## The tree scenarios' tree view, over the List form's nodes or the table's.
branches = |nodes| Win.Ui.tree_view(
	{
		label: "Branches",
		selected: Engine.const(NoSelection),
		on_select: Engine.does([]),
		on_expand: Engine.does([]),
		visible_rows: 12,
	},
	nodes,
)

## The combo scenarios' combo box.
options = |choices| Win.Ui.combo_box({ label: "Options", selected: Engine.const(NoSelection), on_select: Engine.does([]) }, choices)

## Levels alternate a row and a padded column, with the leaf at level zero.
nest = |level| {
	label = Win.Ui.text(cells.items.signal().map(|table| Bench.label(level, Bench.revision(table, level))))
	if level == 0 {
		Win.Ui.panel(design.level, label)
	} else if level % 2 == 0 {
		Win.Ui.hstack(design.level_stack, [label, nest(level - 1)])
	} else {
		Win.Ui.panel(design.level, Win.Ui.vstack(design.level_stack, [label, nest(level - 1)]))
	}
}

raster : U64 -> Win.Ui.ImageSource
raster = |value| match Win.Ui.raster({ width: 4, height: 4, rgba: Bench.pixels(value) }) {
	Ok(image) => RasterImage(image)
	Err(_) => NoImage
}

## The workers example's meter shader, filled to a fraction that moves with each frame.
shader_parameters : U64 -> List(Win.Ui.ShaderParameter)
shader_parameters = |phase| [
	{ name: "mismatch", value: (phase % 10).to_f32() / 10.F32 },
	{ name: "fill_red", value: 0.2 },
	{ name: "fill_green", value: 0.4 },
	{ name: "fill_blue", value: 0.8 },
	{ name: "track_opacity", value: 0.25 },
]

expect Engine.mounts(main) > 0
