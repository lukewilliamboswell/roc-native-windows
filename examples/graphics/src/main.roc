app [grants, main] { pf: platform "../../../platform/main.roc" }

import Graph
import GraphicsStyle
import Readout
import Regions
import Series
import pf.Canvas
import pf.Dashboard
import pf.Engine exposing [Elem, HandlerOf, Signal]
import pf.Grants
import pf.Ui

main : Engine.Program(_)
main = Engine.program_store({}, |_| store, |_| view())

grants = Grants.none

## Each view keeps its committed viewport, and the graph and map keep their
## picked and pointed-at marks.
store = Engine.store(
	Graphics,
	{
		page: Engine.cell("series"),
		series_view: Engine.cell(Canvas.viewport_rest),
		graph_view: Engine.cell(Canvas.viewport_rest),
		graph_selected: Engine.cell(NoNode),
		graph_hover: Engine.cell(NoNode),
		map_view: Engine.cell(Canvas.viewport_rest),
		region_selected: Engine.cell(Ui.Selection.NoSelection),
		region_hover: Engine.cell(NoRegion),
		rainfall_range: Engine.cell(Ui.RangeValue.{ low: Regions.rainfall_min, high: Regions.rainfall_max }),
	}.Engine.Cells,
)

cells = store.cells()

design = GraphicsStyle.{}

palette = Canvas.data_viz(Light)

## Smooth viewport animation for programmatic resets; gesture echoes stay immediate.
animated_motion : Canvas.ViewportMotion
animated_motion = Animate({ duration_ms: 250, ease: EaseOut })

## Canvas colours. Each canvas paints its own paper, so the data colours read
## the same in either window scheme.
colors = {
	paper: Canvas.rgb(0xFC, 0xFC, 0xFD),
	axis_strip: Canvas.rgb(0xE3, 0xEA, 0xF3),
	ink: Canvas.rgb(0x24, 0x29, 0x33),
	muted_ink: Canvas.rgb(0x5B, 0x63, 0x70),
	edge_ink: Canvas.rgb(0x9A, 0xA3, 0xB2),
	highlight: Canvas.rgb(0x1F, 0x5F, 0xD6),
	spark_window: Canvas.rgb(0xCF, 0xE0, 0xF5),
}

view : () -> Elem(Engine.StoreRoot(_))
view = || {
	page = cells.page.signal()
	rainfall = cells.rainfall_range.signal()
	matching_regions = rainfall.map(|r| Regions.all.count_if(|region| Regions.in_range(region, r.low, r.high)))
	regions_badge = matching_regions.map(
		|count|
			if count == Regions.all.len() {
				Badge(count.to_str())
			} else {
				Badge("${count.to_str()}/${Regions.all.len().to_str()}")
			},
	)
	status_summary = { page, matching_regions }.Signal.map(
		|{ page: active, matching_regions: shown }| match active {
			"graph" => "Node graph · ${Graph.nodes.len().to_str()} compiler stages"
			"regions" => "Region map · ${shown.to_str()} of ${Regions.all.len().to_str()} regions in rainfall range"
			_ => "Time series · 12,000 samples"
		},
	)
	status_zoom = {
		page,
		series: cells.series_view.signal(),
		graph: cells.graph_view.signal(),
		map: cells.map_view.signal(),
	}.Signal.map(
		|current| {
			v = match current.page {
				"graph" => current.graph
				"regions" => current.map
				_ => current.series
			}
			"Zoom ${Readout.fixed2(v.scale_x.to_f64())}x"
		},
	)
	Ui.window(
		{
			appearance: Engine.const(design.appearance),
			title: Engine.const(Title("Graphics")),
			startup: { size: Size({ width: 1000, height: 760 }) },
			status_bar: StatusBar(
				Dashboard.status_bar({
					text: status_summary,
					trailing: [
						{ text: status_zoom, width: 104 },
						{ text: Engine.const("Vector Canvas"), width: 112 },
					],
				}),
			),
		},
		Ui.vstack(
			design.page,
			[
				Ui.vstack(
					design.header,
					[
						Ui.text_with("Graphics", design.title),
						Ui.text_with("Vector canvases drawn from Roc data. Drag to pan, Ctrl+wheel or pinch to zoom, and Tab into a canvas to walk its marks with the arrow keys.", design.subtitle),
					],
				),
				Ui.tabs(
					{
						label: "Views",
						selected: page,
						on_select: Engine.handle(|key| [cells.page.set(key)]),
						style: Segmented,
					},
					[
						Ui.tab_with("series", "Time series", { icon: Engine.const(IconGlyph(Eye)), badge: Engine.const(Badge("12k")) }),
						Ui.tab_with("graph", "Node graph", { icon: Engine.const(IconGlyph(Link)), badge: Engine.const(Badge(Graph.nodes.len().to_str())) }),
						Ui.tab_with("regions", "Region map", { icon: Engine.const(IconGlyph(Filter)), badge: regions_badge }),
					],
					Engine.switch(
						page,
						["series", "graph", "regions"],
						|key| match key {
							"graph" => graph_page()
							"regions" => regions_page()
							_ => series_page()
						},
					),
				),
			],
		),
	)
}

## Reset button that animates a canvas back to its fitted rest viewport.
reset_view_button : Signal(ctx, Canvas.Viewport), HandlerOf(ctx, Engine.Click) -> Elem(ctx)
reset_view_button = |viewport, on_press| Ui.button(
	"Reset view",
	{
		on_press,
		enabled: viewport.map(|v| v != Canvas.viewport_rest),
		emphasis: Subtle,
		icon: Engine.const(IconGlyph(Refresh)),
		tooltip: Engine.const("Animate smoothly back to the default view"),
	},
)

## Commit the viewport a gesture previews, so the readouts and the decimated
## line follow it.
commit_viewport : Try(Canvas.ViewportChange, Canvas.ViewportDecodeError), Canvas.Viewport -> Canvas.Viewport
commit_viewport = |change, current| match change {
	Ok(preview) => preview.viewport
	Err(_) => current
}

## The paper under a canvas's marks: a world rectangle far larger than any
## world here, so it fills the canvas wherever the view pans. Screen-space
## layers always paint above world-space ones, so the paper is in world
## space.
paper_layer : {} -> Canvas.Layer(ctx)
paper_layer = |{}| {
	key: "paper",
	kind: Rects({ x: Engine.const([-100_000.0]), y: Same(Engine.const(-100_000.0)), w: Same(Engine.const(200_000.0)), h: Same(Engine.const(200_000.0)) }),
	fill: Same(Engine.const(Color(colors.paper))),
}

## A rectangle fixed to the screen at the top left of a canvas.
strip : Str, F32, F32, Canvas.Rgba -> Canvas.Layer(ctx)
strip = |key, w, h, color| {
	key,
	kind: Rects({ x: Engine.const([0.0]), y: Same(Engine.const(0.0)), w: Same(Engine.const(w)), h: Same(Engine.const(h)) }),
	fill: Same(Engine.const(Color(color))),
	space: ScreenSpace,
}

# --- Time series ---

series_page : () -> Elem(Engine.StoreRoot(_))
series_page = || {
	viewport = cells.series_view.signal()
	line = viewport.map(
		|v| {
			range = Series.visible_range(v.tx, v.scale_x)
			Series.decimate(Series.samples, range.first, range.last, Series.buckets)
		},
	)
	ticks = viewport.map(|v| Series.ticks(v.tx, v.scale_x))
	window = viewport.map(|v| Series.window(v.tx, v.scale_x))
	spark = Series.sparkline(Series.samples)
	w = Series.chart_width
	h = Series.chart_height
	Ui.panel(
		design.card,
		Ui.vstack(
			{ spacing: 8, align: Stretch },
			[
				Canvas.view(
					{
						description: Described({ label: Engine.const("Sensor readings"), details: Engine.const(Details("12,000 samples, decimated to the chart's width")) }),
						width: 720,
						height: Fixed(260),
						world: Engine.const(Canvas.world_rect(0.0, 0.0, w, h)),
						fit: Fill,
						test_id: "series-chart",
						interaction: Interactive({
							viewport,
							motion: animated_motion,
							on_viewport: Handle(Engine.handle(|change| [cells.series_view.update(|current| commit_viewport(change, current))])),
							zoom: Zoom({ min: 1.0, max: 40.0 }),
							pan: Pan(ClampToWorld),
							wheel: CtrlWheelZooms,
							inertia: Bool.False,
						}),
					},
					[
						paper_layer({}),
						{
							key: "normal-band",
							kind: Rects({ x: Engine.const([0.0]), y: Same(Engine.const(120.0)), w: Same(Engine.const(w)), h: Same(Engine.const(50.0)) }),
							fill_gradient: Engine.const(
								Gradient(
									Linear({
										angle_deg: 90.0,
										stops: [
											Canvas.color_stop(Canvas.rgba(0x00, 0x9A, 0x70, 0x38), 0.0),
											Canvas.color_stop(Canvas.rgba(0x00, 0x9A, 0x70, 0x1E), 0.5),
											Canvas.color_stop(Canvas.rgba(0x00, 0x9A, 0x70, 0x0A), 1.0),
										],
									}),
								),
							),
						},
						{
							key: "readings",
							kind: Lines({ x: line.map(|l| l.x), y: line.map(|l| l.y), runs: line.map(|l| [l.x.len().to_u32_wrap()]) }),
							stroke: Same(Engine.const(Color(palette.categorical_5))),
							stroke_width: Same(Engine.const(1.5)),
							join: Round,
						},
						strip("axis", w, Series.axis_height, colors.axis_strip),
						{
							key: "ticks",
							kind: Labels({
								x: ticks.map(|list| list.map(|t| t.screen_x)),
								y: ticks.map(|list| list.map(|_| Series.axis_height / 2.0)),
								text: ticks.map(|list| list.map(|t| t.sample.to_str())),
								font_size: Same(Engine.const(11.0)),
								anchor: Left,
								offset_x: 4.0,
							}),
							fill: Same(Engine.const(Color(colors.muted_ink))),
							space: ScreenSpace,
						},
						{
							key: "tick-marks",
							kind: Rects({
								x: ticks.map(|list| list.map(|t| t.screen_x)),
								y: Same(Engine.const(Series.axis_height - 6.0)),
								w: Same(Engine.const(1.0)),
								h: Same(Engine.const(6.0)),
							}),
							fill: Same(Engine.const(Color(colors.muted_ink))),
							space: ScreenSpace,
						},
					],
				),
				Ui.hstack(
					design.toolbar_row,
					[
						Ui.vstack(
							design.readout_group,
							[
								Ui.status_text(viewport.map(|v| "Chart: ${Readout.viewport(v)}"), {}),
								Ui.text_with(
									viewport.map(
										|v| {
											range = Series.visible_range(v.tx, v.scale_x)
											"Samples ${range.first.to_str()} to ${range.last.to_str()}"
										},
									),
									design.secondary,
								),
							],
						),
						reset_view_button(viewport, Engine.handle(|_| [cells.series_view.set(Canvas.viewport_rest)])),
					],
				),
				Canvas.view(
					{
						description: Described({ label: Engine.const("Whole series with the visible window") }),
						width: 720,
						height: Fixed(48),
						world: Engine.const(Canvas.world_rect(0.0, 0.0, w, Series.spark_height)),
						fit: Fill,
						test_id: "series-sparkline",
					},
					[
						paper_layer({}),
						{
							key: "window",
							kind: Rects({ x: window.map(|win| [win.x]), y: Same(Engine.const(0.0)), w: Same(window.map(|win| win.w)), h: Same(Engine.const(Series.spark_height)) }),
							fill: Same(Engine.const(Color(colors.spark_window))),
						},
						{
							key: "spark",
							kind: Lines({ x: Engine.const(spark.x), y: Engine.const(spark.y), runs: Engine.const([spark.x.len().to_u32_wrap()]) }),
							stroke: Same(Engine.const(Color(palette.categorical_5))),
						},
					],
				),
			],
		),
	)
}

# --- Node graph ---

graph_page : () -> Elem(Engine.StoreRoot(_))
graph_page = || {
	viewport = cells.graph_view.signal()
	selected = cells.graph_selected.signal()
	nodes = Graph.nodes
	lines = Graph.edge_lines
	w = Graph.width
	h = Graph.height
	on_mark = Engine.handle(
		|event| match event {
			Ok(mark) if mark.layer == "nodes" => match mark.kind {
				Click | Focus => [cells.graph_selected.set(Node(mark.id))]
				Enter => [cells.graph_hover.set(Node(mark.id))]
				Leave => [cells.graph_hover.set(NoNode)]
				_ => []
			}
			_ => []
		},
	)
	chosen = selected.map(
		|pick| match pick {
			Node(id) => nodes.get(id.to_u64()).map_ok(|node| [node]) ?? []
			NoNode => []
		},
	)
	Ui.panel(
		design.card,
		Ui.vstack(
			{ spacing: 8, align: Stretch },
			[
				Canvas.view(
					{
						description: Described({ label: Engine.const("Compiler stages"), details: Engine.const(Details("12 stages joined by 12 edges")) }),
						width: 720,
						height: Fixed(300),
						world: Engine.const(Canvas.world_rect(0.0, 0.0, w, h)),
						fit: Fill,
						test_id: "graph",
						interaction: Interactive({
							viewport,
							motion: animated_motion,
							on_viewport: Handle(Engine.handle(|change| [cells.graph_view.update(|current| commit_viewport(change, current))])),
							zoom: Zoom({ min: 0.5, max: 8.0 }),
							pan: Pan(Unbounded),
							wheel: WheelScrollsPage,
							inertia: Bool.False,
							on_mark: Handle(on_mark),
						}),
					},
					[
						paper_layer({}),
						{
							key: "edges",
							kind: Lines({ x: Engine.const(lines.x), y: Engine.const(lines.y), runs: Engine.const(lines.runs) }),
							stroke: Same(Engine.const(Color(colors.edge_ink))),
							stroke_width: Same(Engine.const(2.0)),
							stroke_scaling: Screen,
							cap: Round,
						},
						{
							key: "selection",
							kind: Symbols({
								symbol: Engine.const(InlineGeometry(Canvas.Geometry.unit_circle)),
								x: chosen.map(|list| list.map(|node| node.x)),
								y: chosen.map(|list| list.map(|node| node.y)),
								size: Same(Engine.const(40.0)),
							}),
							stroke: Same(Engine.const(Color(colors.highlight))),
							stroke_width: Same(Engine.const(3.0)),
						},
						{
							key: "nodes",
							kind: Symbols({
								symbol: Engine.const(InlineGeometry(Canvas.Geometry.unit_circle)),
								x: Engine.const(nodes.map(|node| node.x)),
								y: Engine.const(nodes.map(|node| node.y)),
								size: Same(Engine.const(26.0)),
							}),
							fill: PerMark(Engine.const(nodes.map(|node| Color(Canvas.data_viz_hue(palette, node.group))))),
							stroke: Same(Engine.const(Color(colors.paper))),
							stroke_width: Same(Engine.const(2.0)),
							hover: Engine.const({ stroke: Color(colors.highlight) }),
							pick: PickFill,
							preserve_color_in_high_contrast: Bool.True,
							a11y: Labelled({ name: "Stages", role_description: "stage", labels: Engine.const(Graph.names) }),
						},
						{
							key: "names",
							kind: Labels({
								x: Engine.const(nodes.map(|node| node.x)),
								y: Engine.const(nodes.map(|node| node.y)),
								text: Engine.const(Graph.names),
								anchor: Top,
								offset_y: 16.0,
							}),
							fill: Same(Engine.const(Color(colors.ink))),
						},
					],
				),
				Ui.hstack(
					design.toolbar_row,
					[
						Ui.vstack(
							design.readout_group,
							[
								Ui.status_text(
									selected.map(
										|pick| match pick {
											Node(id) => "Selected stage: ${Graph.name_of(id) ?? "unknown"}"
											NoNode => "Selected stage: none"
										},
									),
									{},
								),
								Ui.text_with(
									cells.graph_hover.signal().map(
										|pick| match pick {
											Node(id) => "Pointing at ${Graph.name_of(id) ?? "unknown"}"
											NoNode => "Point at a stage to name it"
										},
									),
									design.secondary,
								),
								Ui.text_with(viewport.map(|v| "Graph: ${Readout.viewport(v)}"), design.secondary),
							],
						),
						reset_view_button(viewport, Engine.handle(|_| [cells.graph_view.set(Canvas.viewport_rest)])),
					],
				),
			],
		),
	)
}

# --- Region map ---

regions_page : () -> Elem(Engine.StoreRoot(_))
regions_page = || {
	viewport = cells.map_view.signal()
	selected = cells.region_selected.signal()
	rainfall = cells.rainfall_range.signal()
	geometry = Regions.geometry.map_ok(|shapes| InlineGeometry(shapes)) ?? NoGeometry
	ramp = palette.sequential
	fills = Regions.all.map(|region| Color(ramp.get(Regions.band(region.rainfall)) ?? palette.categorical_8))
	# Text and markers stay readable on the two darkest bands.
	inks = Regions.all.map(|region| Color(if (Regions.band(region.rainfall) >= 3) colors.paper else colors.ink))
	region_opacities = rainfall.map(
		|r| Regions.all.map(|region| if (Regions.in_range(region, r.low, r.high)) 1.0 else 0.22),
	)
	centres = Regions.centres
	w = Regions.width
	h = Regions.height
	on_mark = Engine.handle(
		|event| match event {
			Ok(mark) if mark.layer == "regions" => match mark.kind {
				Click | Focus => [cells.region_selected.set(Selected(mark.id.to_str()))]
				Enter => [cells.region_hover.set(Region(mark.id))]
				Leave => [cells.region_hover.set(NoRegion)]
				_ => []
			}
			_ => []
		},
	)
	selected_ids = selected.map(
		|selection| match selection {
			Selected(key) => match U32.from_str(key) {
				Ok(id) => OnlyIds([id])
				Err(_) => OnlyIds([])
			}
			NoSelection => OnlyIds([])
		},
	)
	filter_badge = rainfall.map(
		|r| {
			shown = Regions.all.count_if(|region| Regions.in_range(region, r.low, r.high))
			"${r.low.to_str()}–${r.high.to_str()} mm (${shown.to_str()}/${Regions.all.len().to_str()})"
		},
	)
	map_pane = Ui.panel(
		design.pane_card,
		Ui.vstack(
			{ spacing: 8, align: Stretch },
			[
				Canvas.view(
					{
						description: Described({ label: Engine.const("Rainfall by region"), details: Engine.const(Details("12 regions shaded by annual rainfall")) }),
						width: 520,
						height: Fixed(400),
						world: Engine.const(Canvas.world_rect(0.0, 0.0, w, h)),
						test_id: "map",
						interaction: Interactive({
							viewport,
							motion: animated_motion,
							on_viewport: Handle(Engine.handle(|change| [cells.map_view.update(|current| commit_viewport(change, current))])),
							zoom: Zoom({ min: 1.0, max: 6.0 }),
							pan: Pan(Unbounded),
							wheel: WheelZooms,
							inertia: Bool.False,
							on_mark: Handle(on_mark),
						}),
					},
					[
						paper_layer({}),
						{
							key: "regions",
							kind: Shapes(Engine.const(geometry)),
							fill: PerMark(Engine.const(fills)),
							opacity: PerMark(region_opacities),
							stroke: Same(Engine.const(Color(colors.paper))),
							stroke_width: Same(Engine.const(1.5)),
							join: Round,
							hover: Engine.const({ stroke: Color(colors.ink) }),
							pick: PickFill,
							preserve_color_in_high_contrast: Bool.True,
							a11y: Labelled({ name: "Regions", role_description: "region", labels: Engine.const(Regions.all.map(|r| "${r.name}, ${r.rainfall.to_str()} mm")) }),
						},
						{
							key: "selected-outline",
							kind: Shapes(Engine.const(geometry)),
							stroke: Same(Engine.const(Color(colors.highlight))),
							stroke_width: Same(Engine.const(3.0)),
							join: Round,
							visible: selected_ids,
						},
						{
							key: "towns",
							kind: Symbols({
								symbol: Engine.const(InlineGeometry(Canvas.Geometry.unit_square)),
								x: Engine.const(centres.map(|c| c.0)),
								y: Engine.const(centres.map(|c| c.1)),
								size: Same(Engine.const(6.0)),
								rotation: Same(Engine.const(0.785)),
							}),
							fill: PerMark(Engine.const(inks)),
						},
						{
							key: "names",
							kind: Labels({
								x: Engine.const(centres.map(|c| c.0)),
								y: Engine.const(centres.map(|c| c.1)),
								text: Engine.const(Regions.names),
								font_size: Same(Engine.const(11.0)),
								anchor: Top,
								offset_y: 6.0,
							}),
							fill: PerMark(Engine.const(inks)),
						},
					],
				),
				Ui.hstack(
					design.toolbar_row,
					[
						Ui.vstack(
							design.readout_group,
							[
								Ui.status_text(
									selected.map(
										|selection| match selection {
											Selected(key) => region_summary(key)
											NoSelection => "Selected region: none"
										},
									),
									{},
								),
								Ui.text_with(
									cells.region_hover.signal().map(
										|pick| match pick {
											Region(id) => "Pointing at ${Regions.find(id).map_ok(|r| r.name) ?? "unknown"}"
											NoRegion => "Point at a region to name it"
										},
									),
									design.secondary,
								),
								Ui.text_with(viewport.map(|v| "Map: ${Readout.viewport(v)}"), design.secondary),
							],
						),
						reset_view_button(viewport, Engine.handle(|_| [cells.map_view.set(Canvas.viewport_rest)])),
					],
				),
			],
		),
	)
	table_pane = Ui.panel(
		design.pane_card,
		Ui.vstack(
			{ spacing: 8, align: Stretch },
			[
				Ui.hstack(
					design.toolbar_row,
					[
						Ui.text_with("Rainfall filter", design.section_heading),
						Ui.badge(filter_badge, { tone: Engine.const(Accent) }),
					],
				),
				Ui.range_slider(
					rainfall,
					{
						label: Engine.const("Annual rainfall (mm)"),
						range: { min: Regions.rainfall_min, max: Regions.rainfall_max },
						step: Regions.rainfall_step,
						bins: Engine.const(Regions.histogram_bins),
						on_change: Engine.handle(|next| [cells.rainfall_range.set(next)]),
					},
				),
				Canvas.data_table({
					label: Engine.const("Regions"),
					columns: [
						{ key: "name", heading: "Region", values: Engine.const(Regions.names), width: Fixed(130) },
						{ key: "rainfall", heading: "Rainfall (mm)", values: Engine.const(Regions.all.map(|r| r.rainfall.to_str())), width: Fixed(110), align: End, numerals: Tabular },
						{ key: "band", heading: "Band", values: Engine.const(Regions.all.map(|r| Regions.band_name(r.rainfall))), width: Fixed(90) },
					],
					ids: Ids(Engine.const(Regions.ids)),
					selected,
					on_select: Engine.handle(|selection| [cells.region_selected.set(selection)]),
					visible_rows: 12,
					density: Compact,
				}),
			],
		),
	)
	# Default primary width gives the map pane its 520 DIPs plus card padding
	# at the default 1000x760 window size, and the filter/table pane the rest.
	Ui.split_pane(
		{
			orientation: Horizontal,
			initial_primary: 548,
			min_primary: 360,
			min_secondary: 260,
			height: Natural,
		},
		map_pane,
		table_pane,
	)
}

## The readout for the region whose id is `key`.
region_summary : Str -> Str
region_summary = |key| match region_for(key) {
	Ok(region) => "Selected region: ${region.name}, ${region.rainfall.to_str()} mm"
	Err(_) => "Selected region: none"
}

## The region whose id is `key`.
region_for : Str -> Try(Regions.Region, [NotAnId(Str), UnknownRegion(U32)])
region_for = |key| {
	id = U32.from_str(key) ? |_| NotAnId(key)
	Regions.find(id)
}

expect region_summary("103") == "Selected region: Calder, 905 mm" and region_summary("x") == "Selected region: none"

expect commit_viewport(Err(WrongFieldCount(2)), Canvas.viewport_rest) == Canvas.viewport_rest
