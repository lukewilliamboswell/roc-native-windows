app [grants, main] { pf: platform "../../../platform/main.roc" }

import Analytics
import Graph
import GraphicsStyle
import Readout
import Regions
import Series
import pf.Canvas
import pf.Charts
import pf.Dashboard
import pf.Files
import pf.Format
import pf.GeoMap
import pf.Grants
import pf.Print
import pf.Program
import pf.Signals as Engine exposing [Elem, HandlerOf, Signal]
import pf.SignalsUi as Ui

main : Program.Program(_)
main = Engine.program_store({}, |_| store, |_| view())

grants = Grants.use([Grants.clipboard, Grants.files, Grants.print])

ExportAction : [Idle, ExportSeriesPng, PrintSeriesScene]

initial_export_action : ExportAction
initial_export_action = Idle

SaveRequest : [NoSave, SaveSeriesPng(List(U8)), SaveSeriesSvg(Str)]

initial_save_request : SaveRequest
initial_save_request = NoSave

initial_crosshair : Charts.Core.CrosshairState
initial_crosshair = NoCrosshair

initial_brush : Charts.Core.BrushSelection
initial_brush = NoBrush

initial_selected_ids : Set(Str)
initial_selected_ids = Set.empty()

## Each view keeps its committed viewport, interactive selections, crosshair/brush
## states, and export status.
store = Engine.store(
	Graphics,
	{
		page: Engine.cell("series"),
		series_view: Engine.cell(Canvas.viewport_rest),
		series_width: Engine.cell(Series.chart_width),
		series_crosshair: Engine.cell(initial_crosshair),
		series_brush: Engine.cell(initial_brush),
		export_seq: Engine.cell(0.U64),
		export_action: Engine.cell(initial_export_action),
		save_seq: Engine.cell(0.U64),
		save_request: Engine.cell(initial_save_request),
		export_status: Engine.cell("Ready to export PNG, SVG, or print"),
		export_state: Engine.cell("idle"),
		graph_view: Engine.cell(Canvas.viewport_rest),
		graph_selected: Engine.cell(NoNode),
		graph_hover: Engine.cell(NoNode),
		map_view: Engine.cell(Canvas.viewport_rest),
		map_size: Engine.cell({ width: 520.U32, height: 400.U32 }),
		region_selected: Engine.cell(NoSelection),
		region_selected_ids: Engine.cell(initial_selected_ids),
		region_hover: Engine.cell(NoRegion),
		rainfall_range: Engine.cell(Ui.RangeValue.{ low: Regions.rainfall_min, high: Regions.rainfall_max }),
		map_gesture_note: Engine.cell("Shift+drag box or Alt+drag lasso to multi-select regions"),
		map_selection_mode: Engine.cell("none"),
		analytics_visibility: Engine.cell(Charts.Core.SeriesVisibility.all_visible),
		analytics_selected: Engine.cell(NoSelection),
		analytics_svg_status: Engine.cell("Click Export SVG or Show data table"),
		analytics_svg_state: Engine.cell("idle"),
		analytics_print_seq: Engine.cell(0.U64),
		analytics_print_status: Engine.cell("Ready to print all 6 analytics charts"),
		analytics_print_state: Engine.cell("idle"),
	}.Engine.Cells,
)

cells = store.cells()

design = GraphicsStyle.{}

## Smooth viewport animation for programmatic resets and jumps; gesture echoes stay immediate.
animated_motion : Canvas.ViewportMotion
animated_motion = Animate({ duration_ms: 250, ease: EaseOut })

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
			"analytics" => "Analytics · 6 Fluent 2 charts with interactive legend and table twin"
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
				"analytics" => Canvas.viewport_rest
				_ => current.series
			}
			"Zoom ${Readout.fixed2(v.scale_x.to_f64())}x"
		},
	)
	export_req = cells.export_seq.signal().map2(
		cells.export_action.signal(),
		|seq, act| (seq, act),
	)
	save_req = cells.save_seq.signal().map2(
		cells.save_request.signal(),
		|seq, req| (seq, req),
	)
	Ui.window(
		{
			appearance: Engine.const(design.appearance),
			title: Engine.const(Title("Graphics")),
			startup: { size: Size({ width: 1000, height: 760 }) },
			min_size: Engine.const(Constrained({ width: Dip(720), height: Dip(520) })),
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
				Engine.watch(
					export_req,
					|(seq, act)| match act {
						ExportSeriesPng if seq > 0 => [
							Canvas.export_png({
								reference: "series-chart",
								scale: 2.0,
							}),
						]
						_ => []
					},
					Engine.react(
						|_, res| match res {
							Ok(png_bytes) => [
								cells.save_request.set(SaveSeriesPng(png_bytes)),
								cells.save_seq.update(|n| n + 1),
							]
							Err(err) => [
								cells.export_status.set("PNG export failed: ${Str.inspect(err)}"),
								cells.export_state.set("png-err"),
							]
						},
					),
				),
				Engine.watch(
					save_req,
					|(seq, req)| match req {
						SaveSeriesPng(png_bytes) if seq > 0 => [
							Files.save_file({
								suggested_name: "series-chart.png",
								filters: [{ label: "PNG Image", extensions: ["png"] }],
								default_extension: Extension("png"),
								payload: Bytes(png_bytes),
							}),
						]
						SaveSeriesSvg(svg) if seq > 0 => [
							Files.save_file({
								suggested_name: "series-chart.svg",
								filters: [{ label: "SVG Vector Image", extensions: ["svg"] }],
								default_extension: Extension("svg"),
								payload: Text(svg),
							}),
						]
						_ => []
					},
					Engine.react(
						|(_, req), res| {
							kind = match req {
								SaveSeriesPng(_) => "png"
								SaveSeriesSvg(_) => "svg"
								NoSave => "export"
							}
							match res {
								Ok(Saved({ name, bytes_written })) => {
									size_label = Format.bytes(bytes_written, { decimals: 1 })
									[
										cells.export_status.set("Saved ${name} (${size_label})"),
										cells.export_state.set("${kind}-ok"),
									]
								}
								Ok(Cancelled) => [
									cells.export_status.set("Export cancelled"),
									cells.export_state.set("${kind}-cancelled"),
								]
								Err(err) => [
									cells.export_status.set("Export failed: ${Str.inspect(err)}"),
									cells.export_state.set("${kind}-err"),
								]
							}
						},
					),
				),
				Engine.watch(
					export_req,
					|(seq, act)| match act {
						PrintSeriesScene if seq > 0 => [
							Print.scene({
								target_ref: "series-chart",
								doc_name: "Sensor Readings",
								orientation: Landscape,
								scale: FitToPage,
								quality: Standard,
								theme: LightPaper,
							}),
						]
						_ => []
					},
					Engine.react(
						|_, res| match res {
							Ok({ pages_printed, copies }) => [
								cells.export_status.set("Printed ${pages_printed.to_str()} page(s) (${copies.to_str()} copy)"),
								cells.export_state.set("print-ok"),
							]
							Err(Cancelled) => [
								cells.export_status.set("Print cancelled"),
								cells.export_state.set("print-cancelled"),
							]
							Err(err) => [
								cells.export_status.set("Print failed: ${Str.inspect(err)}"),
								cells.export_state.set("print-err"),
							]
						},
					),
				),
				Ui.vstack(
					design.header,
					[
						Ui.text_with("Graphics", design.title),
						Ui.text_with(
							page.map(
								|active| match active {
									"graph" => "Retained stage graph drawn from Roc data. Drag to pan, click a stage to select, and hover to inspect."
									"regions" => "Thematic GeoMap with linked table. Drag to pan, wheel to zoom, Shift+drag to box-select, and Alt+drag to lasso."
									"analytics" => "Analytical Charts rendered from Roc data. Click legend entries to toggle series visibility, or export SVG."
									_ => "12,000 samples decimated to viewport width. Drag to pan, Shift+drag to brush-zoom, Ctrl+wheel to zoom, and hover to inspect."
								},
							),
							design.subtitle,
						),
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
						Ui.tab_with("analytics", "Analytics", { icon: Engine.const(IconGlyph(Star)), badge: Engine.const(Badge("6")) }),
					],
					Engine.switch(
						page,
						["series", "graph", "regions", "analytics"],
						|key| match key {
							"graph" => graph_page()
							"regions" => regions_page()
							"analytics" => analytics_page()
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

# --- Time series ---

series_max_zoom : F32
series_max_zoom = 40.0

## Clamp a brush-computed Time series viewport to the canvas zoom and world bounds.
clamp_series_viewport : Canvas.Viewport -> Canvas.Viewport
clamp_series_viewport = |vp| {
	w = Series.chart_width
	raw_sx = vp.scale_x.max(1.0)
	scale_x = raw_sx.min(series_max_zoom)
	tx_adjusted =
		if raw_sx > series_max_zoom {
			cx = (w * 0.5 - vp.tx) / raw_sx
			w * 0.5 - cx * scale_x
		} else {
			vp.tx
		}
	min_tx = w * (1.0 - scale_x)
	tx = tx_adjusted.max(min_tx).min(0.0)
	Canvas.Viewport.{ tx, ty: 0.0, scale_x, scale_y: 1.0 }
}

series_page : () -> Elem(Engine.StoreRoot(_))
series_page = || {
	viewport = cells.series_view.signal()
	canvas_width = cells.series_width.signal()
	crosshair = cells.series_crosshair.signal()
	brush = cells.series_brush.signal()
	line = viewport.map(
		|v| {
			range = Series.overscan_range(v.tx, v.scale_x)
			Series.decimate(Series.samples, range.first, range.last, range.buckets)
		},
	)
	w = Series.chart_width
	h = Series.chart_height
	screen_frame = canvas_width.map(Series.plot_frame_for)
	scale_dip = canvas_width.map(|cw| cw / w)
	ticks = viewport.map2(
		scale_dip,
		|v, sd| Series.ticks(v.tx, v.scale_x).map(|t| { sample: t.sample, screen_x: t.screen_x * sd }),
	)
	window = viewport.map(|v| Series.window(v.tx, v.scale_x))
	spark = Series.sparkline(Series.samples)
	plot_clip = screen_frame.map(Charts.Core.PlotFrame.clip)
	crosshair_markers = crosshair.map(
		|st| match st {
			NoCrosshair => []
			ActiveCrosshair(pt) => [{ y_dip: pt.y_dip, token: "@viz.5" }]
		},
	)
	crosshair_overlay_layers = Charts.Core.crosshair_layers_s(screen_frame, crosshair, crosshair_markers)
	tooltip_open = crosshair.map(
		|st| match st {
			NoCrosshair => Bool.False
			ActiveCrosshair(_) => Bool.True
		},
	)
	tooltip_anchor = screen_frame.map2(
		crosshair,
		|frame, st| match Charts.Core.crosshair_anchor(frame, st) {
			NoAnchor => Ui.AnchorRect.{ x: 0.0, y: 0.0 }
			Anchor(rect) => Ui.AnchorRect.{ x: rect.x, y: rect.y, w: rect.w, h: rect.h }
		},
	)
	tooltip_text = crosshair.map(
		|st| match st {
			NoCrosshair => ""
			ActiveCrosshair(pt) => Series.format_crosshair(pt)
		},
	)
	on_brush = Engine.handle(
		|ev| match ev {
			Ok(b) => {
				next_brush = Charts.Core.step_brush(NoBrush, b)
				match next_brush {
					Brushed(range) => {
						zoomed = clamp_series_viewport(Charts.Core.viewport_for_brush(range, Canvas.world_rect(0.0, 0.0, w, h), X))
						[cells.series_brush.set(Brushed(range)), cells.series_view.set(zoomed)]
					}
					other => [cells.series_brush.set(other)]
				}
			}
			Err(_) => []
		},
	)
	on_pointer_move = Engine.handle_by(
		viewport.map2(canvas_width, |v, cw| (v, cw)),
		|(v, cw), ev| match ev {
			Ok(ptr) => [cells.series_crosshair.set(ActiveCrosshair(Series.crosshair_at_width(ptr.x_dip.to_f32_wrap(), cw, v)))]
			Err(_) => []
		},
	)
	on_hover_change = Engine.handle(
		|hovered| if hovered {
			[]
		} else {
			[cells.series_crosshair.set(NoCrosshair)]
		},
	)
	on_export_svg = Engine.handle_by(
		viewport,
		|v, _| {
			svg = Charts.Core.emit_svg(Series.vector_scene(v), {})
			[
				cells.save_request.set(SaveSeriesSvg(svg)),
				cells.save_seq.update(|n| n + 1),
			]
		},
	)
	on_copy_result = Engine.handle(
		|result| match result {
			Copied => [
				cells.export_status.set("PNG copied to clipboard"),
				cells.export_state.set("copy-ok"),
			]
			other => [
				cells.export_status.set("Copy PNG: ${Str.inspect(other)}"),
				cells.export_state.set("copy-err"),
			]
		},
	)
	y_grid_xs = screen_frame.map(|f| Series.y_ticks.fold([], |acc, _| acc.append(f.plot.x).append(f.width)))
	y_grid_ys = Series.y_ticks.fold([], |acc, t| acc.append(t.y).append(t.y))
	y_grid_runs = Series.y_ticks.map(|_| 2.U32)
	series_base_layers : List(Canvas.Layer(_))
	series_base_layers = [
		{
			key: "y-gridlines",
			kind: Lines({
				x: y_grid_xs,
				y: Engine.const(y_grid_ys),
				runs: Engine.const(y_grid_runs),
			}),
			stroke: Same(Engine.const(Token("@viz.gridline"))),
			stroke_width: Same(Engine.const(1.0)),
			space: ScreenSpace,
		},
		{
			key: "normal-band",
			kind: Rects({ x: Engine.const([Series.plot_left]), y: Same(Engine.const(120.0)), w: Same(Engine.const(w - Series.plot_left)), h: Same(Engine.const(50.0)) }),
			fill_gradient: FillGradient(
				Engine.const(
					Gradient(
						Linear({
							angle_deg: 90.0,
							stops: [
								Canvas.token_stop("@viz.3*0.24", 0.0),
								Canvas.token_stop("@viz.3*0.12", 0.5),
								Canvas.token_stop("@viz.3*0.03", 1.0),
							],
						}),
					),
				),
			),
			clip: Clip(plot_clip),
		},
		{
			key: "readings",
			kind: Lines({ x: line.map(|l| l.x), y: line.map(|l| l.y), runs: line.map(|l| [l.x.len().to_u32_wrap()]) }),
			stroke: Same(Engine.const(Token("@viz.5"))),
			stroke_width: Same(Engine.const(1.5)),
			join: Round,
			clip: Clip(plot_clip),
		},
		{
			key: "axis-rule",
			kind: Lines({
				x: screen_frame.map(|f| [f.plot.x, f.width]),
				y: Engine.const([Series.axis_height, Series.axis_height]),
				runs: Engine.const([2.U32]),
			}),
			stroke: Same(Engine.const(Token("@viz.axis"))),
			stroke_width: Same(Engine.const(1.0)),
			space: ScreenSpace,
		},
		{
			key: "ticks",
			kind: Labels({
				x: ticks.map(|list| list.map(|t| t.screen_x)),
				y: ticks.map(|list| list.map(|_| Series.axis_height - 10.0)),
				text: ticks.map(|list| list.map(|t| Format.integer(t.sample.to_i64_wrap(), {}))),
				font_size: Same(Engine.const(11.0)),
				numerals: Tabular,
				anchor: Left,
				offset_x: 4.0,
			}),
			fill: Same(Engine.const(Token("@viz.label"))),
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
			fill: Same(Engine.const(Token("@viz.axis"))),
			space: ScreenSpace,
		},
		{
			key: "y-ticks",
			kind: Labels({
				x: screen_frame.map(|f| Series.y_ticks.map(|_| f.plot.x - 6.0)),
				y: Engine.const(Series.y_ticks.map(|t| t.y)),
				text: Engine.const(Series.y_ticks.map(|t| Format.integer(t.value, {}))),
				font_size: Same(Engine.const(10.0)),
				numerals: Tabular,
				anchor: Right,
			}),
			fill: Same(Engine.const(Token("@viz.label"))),
			space: ScreenSpace,
		},
	]
	series_canvas = Canvas.view(
		{
			description: Described({ label: Engine.const("Sensor readings"), details: Engine.const(Details("12,000 samples, decimated to the chart's width")) }),
			width: Fill,
			height: Fixed(260),
			world: Engine.const(Canvas.world_rect(0.0, 0.0, w, h)),
			fit: Fill,
			reference: "series-chart",
			test_id: "series-chart",
			brush_bounds: BrushBounds(plot_clip),
			on_size: Handle(Engine.handle(|sz| [cells.series_width.set(sz.width.to_f32().max(Series.plot_left + 1.0))])),
			interaction: Interactive({
				viewport,
				motion: animated_motion,
				on_viewport: Handle(Engine.handle(|change| [cells.series_view.update(|current| commit_viewport(change, current))])),
				zoom: Zoom({ min: 1.0, max: series_max_zoom }),
				zoom_axis: X,
				pan: Pan(ClampToWorld),
				pan_axis: X,
				wheel: CtrlWheelZooms,
				inertia: Bool.False,
				shift_brush: ShiftBrush(BrushX),
				on_brush: Handle(on_brush),
				on_pointer_move: Handle(on_pointer_move),
				on_hover_change: Handle(on_hover_change),
			}),
		},
		series_base_layers.concat(crosshair_overlay_layers),
	)
	series_tooltip = Ui.anchored_tooltip(
		{
			open: tooltip_open,
			anchor: tooltip_anchor,
			placement: Top,
			gap_dip: 8,
		},
		Ui.text_with(tooltip_text, { style: Caption, numerals: Tabular }),
	)
	brush_note = brush.map(
		|state| match state {
			NoBrush => "Shift+drag horizontally on the chart to brush-zoom"
			Brushing(_) => "Brushing sample window..."
			Brushed(r) => {
				plot_w = (w - Series.plot_left).to_f64()
				lo = ((r.x0 - Series.plot_left.to_f64()) / plot_w * Series.count.to_f64()).round_to_i64_try() ?? 0
				hi = ((r.x1 - Series.plot_left.to_f64()) / plot_w * Series.count.to_f64()).round_to_i64_try() ?? 0
				"Brushed samples ${Format.integer(lo.max(0), {})}–${Format.integer(hi.min(11_999), {})}"
			}
		},
	)
	Ui.panel(
		design.card,
		Ui.vstack(
			{ spacing: 8, align: Stretch },
			[
				Ui.vstack({ spacing: 0, align: Stretch }, [series_canvas, series_tooltip]),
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
								Ui.text_with(brush_note, design.caption),
							],
						),
						Ui.hstack(
							{ spacing: 6, align: Center },
							[
								Canvas.copy_button(
									Engine.const("Copy PNG"),
									{
										reference: "series-chart",
										on_result: on_copy_result,
										emphasis: Subtle,
										icon: Engine.const(IconGlyph(Copy)),
									},
								),
								Ui.button(
									"Export PNG",
									{
										on_press: Engine.does([cells.export_action.set(ExportSeriesPng), cells.export_seq.update(|n| n + 1)]),
										emphasis: Subtle,
										icon: Engine.const(IconGlyph(Download)),
									},
								),
								Ui.button(
									"Export SVG",
									{
										on_press: on_export_svg,
										emphasis: Subtle,
										icon: Engine.const(IconGlyph(File)),
									},
								),
								Ui.button(
									"Print",
									{
										on_press: Engine.does([cells.export_action.set(PrintSeriesScene), cells.export_seq.update(|n| n + 1)]),
										emphasis: Subtle,
									},
								),
								reset_view_button(
									viewport,
									Engine.handle(|_| [cells.series_view.set(Canvas.viewport_rest), cells.series_brush.set(NoBrush)]),
								),
							],
						),
					],
				),
				Ui.hstack(
					{ spacing: 8, align: Center },
					[
						Ui.text_with(cells.export_status.signal(), design.caption),
						Engine.element(
							"prim-text",
							[
								Engine.test_id("export-state"),
								Engine.attr("color", "@text.tertiary"),
								Engine.attr("text-style", "caption"),
							],
							[Engine.text_s(cells.export_state.signal())],
						),
					],
				),
				Canvas.view(
					{
						description: Described({ label: Engine.const("Whole series with the visible window") }),
						width: Fill,
						height: Fixed(48),
						world: Engine.const(Canvas.world_rect(Series.plot_left, 0.0, w - Series.plot_left, Series.spark_height)),
						fit: Fill,
						test_id: "series-sparkline",
					},
					[
						{
							key: "window",
							kind: Rects({ x: window.map(|win| [win.x]), y: Same(Engine.const(0.0)), w: Same(window.map(|win| win.w)), h: Same(Engine.const(Series.spark_height)) }),
							fill: Same(Engine.const(Token("@viz.brush.fill"))),
							stroke: Same(Engine.const(Token("@viz.brush.stroke"))),
							stroke_width: Same(Engine.const(1.0)),
						},
						{
							key: "spark",
							kind: Lines({ x: Engine.const(spark.x), y: Engine.const(spark.y), runs: Engine.const([spark.x.len().to_u32_wrap()]) }),
							stroke: Same(Engine.const(Token("@viz.5"))),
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
						{
							key: "edges",
							kind: Lines({ x: Engine.const(lines.x), y: Engine.const(lines.y), runs: Engine.const(lines.runs) }),
							stroke: Same(Engine.const(Token("@viz.axis"))),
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
							stroke: Same(Engine.const(Token("@accent.default"))),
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
							fill: PerMark(Engine.const(nodes.map(|node| Token(Charts.Core.series_channel(node.group).token)))),
							stroke: Same(Engine.const(Token("@card.default"))),
							stroke_width: Same(Engine.const(2.0)),
							hover: Hover(Engine.const({ stroke: Token("@accent.default") })),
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
							fill: Same(Engine.const(Token("@viz.title"))),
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

# --- Region map (pure-Roc GeoMap.map) ---

regions_page : () -> Elem(Engine.StoreRoot(_))
regions_page = || {
	viewport = cells.map_view.signal()
	canvas_size = cells.map_size.signal()
	selected = cells.region_selected.signal()
	selected_set = cells.region_selected_ids.signal()
	rainfall = cells.rainfall_range.signal()
	geometry = Regions.geometry.map_ok(|shapes| InlineGeometry(shapes)) ?? NoGeometry
	region_opacities = rainfall.map(
		|r| Regions.all.map(|region| if (Regions.in_range(region, r.low, r.high)) 1.0.F64 else 0.22.F64),
	)
	centres = Regions.centres
	home_rect = Canvas.world_rect(0.0, 0.0, Regions.width, Regions.height)
	on_mark = Engine.handle(
		|event| match event {
			Ok(mark) if mark.layer == "regions" => match mark.kind {
				Click | Focus => {
					key = mark.id.to_str()
					[
						cells.region_selected.set(Selected(key)),
						cells.region_selected_ids.set(Set.single(key)),
					]
				}
				Enter => [cells.region_hover.set(Region(mark.id))]
				Leave => [cells.region_hover.set(NoRegion)]
				_ => []
			}
			_ => []
		},
	)
	on_rect = Engine.handle(
		|sel| match sel {
			RectEnd(rect) => {
				hits = Regions.ids_in_rect(rect)
				apply_spatial_selection("Rect", hits)
			}
			RectCancel => [cells.map_gesture_note.set("Rectangle selection cancelled")]
			_ => []
		},
	)
	on_lasso = Engine.handle(
		|sel| match sel {
			LassoEnd(points) => {
				hits = Regions.ids_in_polygon(points)
				apply_spatial_selection("Lasso", hits)
			}
			LassoCancel => [cells.map_gesture_note.set("Lasso selection cancelled")]
			_ => []
		},
	)
	on_jump = Engine.handle_by(
		canvas_size,
		|sz, bounds| {
			target_vp = Canvas.Geometry.viewport_for_bounds({
				home: home_rect,
				target: bounds,
				canvas_w: sz.width.max(1).to_f32(),
				canvas_h: sz.height.max(1).to_f32(),
				fit: Contain,
				y_axis: YDown,
				padding_frac: 0.08,
				min_zoom: 1.0,
				max_zoom: 6.0,
			})
			[cells.map_view.set(target_vp)]
		},
	)
	selected_ids_u32 = { single: selected, multi: selected_set }.Signal.map(
		|{ single, multi }| {
			var $ids = []
			for key in multi.to_list() {
				match U32.from_str(key) {
					Ok(id) => {
						$ids = $ids.append(id)
					}
					Err(_) => {}
				}
			}
			if $ids.is_empty() {
				match single {
					Selected(key) => match U32.from_str(key) {
						Ok(id) => [id]
						Err(_) => []
					}
					NoSelection => []
				}
			} else {
				$ids
			}
		},
	)
	selection_count = selected_ids_u32.map(List.len)
	filter_badge = rainfall.map(
		|r| {
			shown = Regions.all.count_if(|region| Regions.in_range(region, r.low, r.high))
			"${r.low.to_str()}–${r.high.to_str()} mm (${shown.to_str()}/${Regions.all.len().to_str()})"
		},
	)
	hover_anchor = { hover: cells.region_hover.signal(), v: viewport }.Signal.map(
		|{ hover, v }| match hover {
			NoRegion => NoAnchor
			Region(id) => match Regions.centre_of(id) {
				Ok((cx, cy)) => Anchor(Ui.AnchorRect.{ x: cx * v.scale_x + v.tx, y: cy * v.scale_y + v.ty })
				Err(_) => NoAnchor
			}
		},
	)
	hover_tooltip_text = cells.region_hover.signal().map(
		|hover| match hover {
			NoRegion => ""
			Region(id) => match Regions.find(id) {
				Ok(r) => "${r.name} · ${Format.integer(r.rainfall.to_i64(), {})} mm (${Regions.band_name(r.rainfall)})"
				Err(_) => ""
			}
		},
	)
	Ui.panel(
		design.card,
		Ui.vstack(
			{ spacing: 6, align: Stretch },
			[
				Ui.hstack(
					design.toolbar_row,
					[
						Ui.hstack(
							{ spacing: 8, align: Center },
							[
								Ui.text_with("Rainfall filter", design.section_heading),
								Ui.badge(filter_badge, { tone: Engine.const(Accent) }),
							],
						),
						Ui.hstack(
							{ spacing: 8, align: Center },
							[
								Ui.text_with(cells.map_gesture_note.signal(), design.caption),
								Engine.element(
									"prim-text",
									[
										Engine.test_id("map-selection-mode"),
										Engine.attr("color", "@text.tertiary"),
										Engine.attr("text-style", "caption"),
									],
									[Engine.text_s(cells.map_selection_mode.signal())],
								),
							],
						),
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
				GeoMap.map({
					description: Described({ label: Engine.const("Rainfall by region"), details: Engine.const(Details("12 regions shaded by annual rainfall with stations and runoff flows")) }),
					world: Engine.const(home_rect),
					height: Fixed(320),
					fit: Contain,
					y_axis: YDown,
					viewport,
					on_viewport: Engine.handle(|change| [cells.map_view.update(|current| commit_viewport(change, current))]),
					on_canvas_size: Handle(Engine.handle(|sz| [cells.map_size.set(sz)])),
					zoom_range: { min: 1.0, max: 6.0 },
					wheel: WheelZooms,
					motion: animated_motion,
					reference: "regions-map",
					test_id: "map",
					layers: [
						BaseOutline({
							key: "base-land",
							geometry: Engine.const(geometry),
						}),
						Choropleth({
							key: "regions",
							geometry: Engine.const(geometry),
							values: Engine.const(Regions.all.map(|r| Ok(r.rainfall.to_f64()))),
							alpha_weights: AlphaBy(region_opacities),
							classify: Quantile(5),
							palette: ViridisLight,
							a11y: Labelled({
								name: "Regions",
								role_description: "region",
								labels: Engine.const(Regions.all.map(|r| "${r.name}, ${r.rainfall.to_str()} mm")),
							}),
						}),
						FlowLines({
							key: "watershed-flows",
							flows: Engine.const(Regions.flows),
							curve_offset_ratio: 0.18,
							width_range_dip: (1.4, 5.0),
							show_arrowheads: Bool.True,
							arrowhead_size_dip: 7.0,
							stroke: Same(Engine.const(Token("@viz.5"))),
							opacity: Engine.const(0.75),
							pickable: Bool.False,
						}),
						ProportionalSymbols({
							key: "stations",
							x: Engine.const(centres.map(|c| c.0)),
							y: Engine.const(centres.map(|c| c.1)),
							ids: Ids(Engine.const(Regions.ids)),
							values: Engine.const(Regions.all.map(|r| r.rainfall.to_f64())),
							max_radius_dip: 8.5,
							min_radius_dip: 3.0,
							fill: Same(Engine.const(Token("@viz.1*0.85"))),
							stroke: Same(Engine.const(Token("@map.separator"))),
							pickable: Bool.False,
						}),
						SelectionHighlight({
							key: "selected-outline",
							geometry: Engine.const(geometry),
							selected_ids: selected_ids_u32,
						}),
						Labels({
							key: "names",
							x: Engine.const(centres.map(|c| c.0)),
							y: Engine.const(centres.map(|c| c.1)),
							text: Engine.const(Regions.names),
							font_size: 11.0,
							anchor: Top,
							offset_y: 8.0,
						}),
					],
					selection_gestures: RectAndLasso({
						on_rect,
						on_lasso,
						lasso_step_dip: 4.0,
					}),
					on_mark: Handle(on_mark),
					selection_count,
					on_clear_selection: Handle(
						Engine.does([
							cells.region_selected.set(NoSelection),
							cells.region_selected_ids.set(Set.empty()),
							cells.map_gesture_note.set("Selection cleared"),
						]),
					),
					jumps: Regions.jumps,
					on_jump: Handle(on_jump),
					show_zoom_controls: Bool.True,
					scale_bar: ScaleBar({
						meters_per_world_unit: 250.0,
						units: Metric,
						anchor: BottomRight,
					}),
					legend: Engine.const(Legend(Regions.legend_spec)),
					attribution: "Synthetic watershed",
					hover_tooltip: AnchoredTooltip({
						anchor: hover_anchor,
						content: Ui.text_with(hover_tooltip_text, { style: Caption, numerals: Tabular }),
						placement: Top,
						gap_dip: 8,
					}),
					table_twin: SplitTableTwin({
						orientation: BesideCanvas,
						initial_map_dip: 548,
						min_map_dip: 360,
						min_table_dip: 260,
						feature_bounds: Engine.const(Regions.bounds_by_id),
						on_zoom_to_feature: Handle(on_jump),
						table: {
							label: Engine.const("Regions"),
							columns: [
								{ key: "name", heading: "Region", values: Engine.const(Regions.names), width: Fixed(124) },
								{ key: "rainfall", heading: "Rainfall (mm)", values: Engine.const(Regions.all.map(|r| Format.integer(r.rainfall.to_i64(), {}))), width: Fixed(104), align: End, numerals: Tabular },
								{ key: "band", heading: "Band", values: Engine.const(Regions.all.map(|r| Regions.band_name(r.rainfall))), width: Fixed(86) },
							],
							ids: Ids(Engine.const(Regions.ids)),
							selection_mode: MultiSelect,
							selected,
							on_select: Engine.handle(
								|selection| match selection {
									Selected(key) => [cells.region_selected.set(Selected(key)), cells.region_selected_ids.set(Set.single(key))]
									NoSelection => [cells.region_selected.set(NoSelection), cells.region_selected_ids.set(Set.empty())]
								},
							),
							selected_ids: selected_set,
							on_select_ids: Handle(
								Engine.handle_by(
									selected_set,
									|prev_ids, next_ids| {
										picked = match next_ids.to_list().find_first(|k| !prev_ids.contains(k)) {
											Ok(k) => Selected(k)
											Err(_) => match next_ids.to_list().first() {
												Ok(k) => Selected(k)
												Err(_) => NoSelection
											}
										}
										[cells.region_selected_ids.set(next_ids), cells.region_selected.set(picked)]
									},
								),
							),
							visible_rows: 12,
							height: Fill,
							density: Compact,
						},
					}),
				}),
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
}

apply_spatial_selection : Str, List(U32) -> List(_)
apply_spatial_selection = |kind, ids| {
	keys = ids.map(U32.to_str)
	first_sel = match keys.first() {
		Ok(k) => Selected(k)
		Err(_) => NoSelection
	}
	note = "${kind} selected ${ids.len().to_str()} region(s)"
	mode = if (kind == "Rect") "rect" else "lasso"
	[
		cells.region_selected_ids.set(Set.from_list(keys)),
		cells.region_selected.set(first_sel),
		cells.map_gesture_note.set(note),
		cells.map_selection_mode.set(mode),
	]
}

# --- Analytics (Charts + Format showcase) ---

analytics_page : () -> Elem(Engine.StoreRoot(_))
analytics_page = || {
	vis = cells.analytics_visibility.signal()
	on_toggle = Engine.handle(|key| [cells.analytics_visibility.update(|cur| cur.toggle(key))])
	on_export_line_svg = Engine.handle_by(
		vis,
		|cur, _| {
			svg = Charts.Core.emit_svg(Analytics.line_vector_scene(cur), {})
			size_label = Format.bytes(svg.to_utf8().len(), { decimals: 1 })
			[
				cells.analytics_svg_status.set("Analytics SVG exported (${size_label})"),
				cells.analytics_svg_state.set("svg-ok"),
			]
		},
	)
	Ui.vstack(
		{ spacing: 12, align: Stretch },
		[
			Engine.watch_latest(
				cells.analytics_print_seq.signal(),
				|seq|
					if seq == 0 {
						[]
					} else {
						[
							Print.pages({
								doc_name: "Analytics Report",
								pages: [
									SceneRef("analytics-line"),
									SceneRef("analytics-area"),
									SceneRef("analytics-bar"),
									SceneRef("analytics-histogram"),
									SceneRef("analytics-scatter"),
									SceneRef("analytics-heatmap"),
								],
								orientation: Landscape,
								scale: FitToPage,
								quality: Standard,
								theme: LightPaper,
								dialog: NativePreview,
							}),
						]
					},
				Engine.react(
					|_, res| match res {
						Ok({ pages_printed, copies }) => {
							page_word = if (pages_printed == 1) "page" else "pages"
							copy_word = if (copies == 1) "copy" else "copies"
							[
								cells.analytics_print_status.set("Printed ${pages_printed.to_str()} ${page_word} (${copies.to_str()} ${copy_word})"),
								cells.analytics_print_state.set("print-ok"),
							]
						}
						Err(Cancelled) => [
							cells.analytics_print_status.set("Report print cancelled"),
							cells.analytics_print_state.set("print-cancelled"),
						]
						Err(err) => [
							cells.analytics_print_status.set("Report print failed: ${Str.inspect(err)}"),
							cells.analytics_print_state.set("print-err"),
						]
					},
				),
			),
			Ui.hstack(
				design.toolbar_row,
				[
					Ui.hstack(
						{ spacing: 8, align: Center },
						[
							Ui.text_with(cells.analytics_print_status.signal(), design.caption),
							Engine.element(
								"prim-text",
								[
									Engine.test_id("analytics-print-state"),
									Engine.attr("color", "@text.tertiary"),
									Engine.attr("text-style", "caption"),
								],
								[Engine.text_s(cells.analytics_print_state.signal())],
							),
						],
					),
					Ui.button(
						"Print Report (Multi-Page)...",
						{
							on_press: Engine.handle(|_| [cells.analytics_print_seq.update(|n| n + 1)]),
							emphasis: Subtle,
							icon: Engine.const(IconGlyph(Codepoint(0xE749))),
							tooltip: Engine.const("Open native Windows Print Preview for all 6 analytics charts"),
						},
					),
				],
			),
			Charts.chart_card(
				{
					title: Engine.const("Quarterly telemetry"),
					subtitle: cells.analytics_svg_status.signal(),
					canvas_reference: "analytics-line",
					on_export_svg: Handle(on_export_line_svg),
					legend: Legend(
						Ui.hstack(
							{ spacing: 12, align: Center, justify: SpaceBetween },
							[
								Charts.legend({
									items: Engine.const(Analytics.line_legend_items),
									visibility: vis,
									on_toggle,
								}),
								Engine.element(
									"prim-text",
									[
										Engine.test_id("analytics-svg-state"),
										Engine.attr("color", "@text.tertiary"),
										Engine.attr("text-style", "caption"),
									],
									[Engine.text_s(cells.analytics_svg_state.signal())],
								),
							],
						),
					),
					data_table: DataTable({
						label: Engine.const("Telemetry table"),
						columns: [
							{ key: "month", heading: "Month", values: Engine.const(Analytics.months), width: Fixed(90) },
							{ key: "requests", heading: "Requests", values: Engine.const(Analytics.line_table_requests), width: Fixed(110), align: End, numerals: Tabular },
							{ key: "hit_rate", heading: "Cache hit rate", values: Engine.const(Analytics.line_table_hit_rate), width: Fixed(120), align: End, numerals: Tabular },
						],
						selected: cells.analytics_selected.signal(),
						on_select: Engine.handle(|sel| [cells.analytics_selected.set(sel)]),
						visible_rows: 6,
						density: Compact,
					}),
				},
				Charts.line_chart({
					series: Engine.const(Analytics.line_series),
					description: Described({ label: Engine.const("Quarterly telemetry line chart") }),
					width: Fixed(860),
					height: Fixed(220),
					x_title: "Month",
					y_title: "Rate",
					curve: MonotoneX,
					visibility: vis,
					behavior: { reference: "analytics-line" },
				}),
			),
			Ui.grid(
				{ columns: AutoFill({ min_width: 448 }), column_gap: 12, row_gap: 12 },
				[
					Ui.panel(
						design.card,
						Ui.vstack(
							{ spacing: 6, align: Stretch },
							[
								Ui.text_with("Stacked capacity", design.section_heading),
								Charts.area_chart({
									series: Engine.const(Analytics.area_series),
									description: Described({ label: Engine.const("Stacked capacity area chart") }),
									width: Fixed(420),
									height: Fixed(200),
									stack: StackedArea,
									curve: MonotoneX,
									y_title: "Units",
									behavior: { reference: "analytics-area" },
								}),
							],
						),
					),
					Ui.panel(
						design.card,
						Ui.vstack(
							{ spacing: 6, align: Stretch },
							[
								Ui.text_with("Regional throughput", design.section_heading),
								Charts.bar_chart({
									categories: Engine.const(Analytics.bar_categories),
									series: Engine.const(Analytics.bar_series),
									description: Described({ label: Engine.const("Regional throughput bar chart") }),
									width: Fixed(420),
									height: Fixed(200),
									show_value_labels: Bool.True,
									y_title: "Ops/s",
									behavior: { reference: "analytics-bar" },
								}),
							],
						),
					),
					Ui.panel(
						design.card,
						Ui.vstack(
							{ spacing: 6, align: Stretch },
							[
								Ui.text_with("Latency histogram", design.section_heading),
								Charts.histogram({
									values: Engine.const(Analytics.histogram_values),
									description: Described({ label: Engine.const("Latency distribution histogram") }),
									width: Fixed(420),
									height: Fixed(200),
									show_mean_line: Bool.True,
									x_title: "ms",
									y_title: "Count",
									behavior: { reference: "analytics-histogram" },
								}),
							],
						),
					),
					Ui.panel(
						design.card,
						Ui.vstack(
							{ spacing: 6, align: Stretch },
							[
								Ui.text_with("Throughput vs latency", design.section_heading),
								Charts.scatter_plot({
									series: Engine.const(Analytics.scatter_series),
									description: Described({ label: Engine.const("Throughput versus latency scatter plot") }),
									width: Fixed(420),
									height: Fixed(200),
									show_trendline: Bool.True,
									x_title: "Throughput",
									y_title: "p95 ms",
									behavior: { reference: "analytics-scatter" },
								}),
							],
						),
					),
				],
			),
			Ui.panel(
				design.card,
				Ui.vstack(
					{ spacing: 6, align: Stretch },
					[
						Ui.text_with("Weekday load matrix", design.section_heading),
						Charts.heatmap_matrix({
							x_labels: Engine.const(Analytics.heatmap_x_labels),
							y_labels: Engine.const(Analytics.heatmap_y_labels),
							cells: Engine.const(Analytics.heatmap_cells),
							description: Described({ label: Engine.const("Weekday hourly load heatmap matrix") }),
							height: Fixed(220),
							ramp: SequentialRamp,
							show_cell_values: Bool.True,
							behavior: { reference: "analytics-heatmap" },
						}),
					],
				),
			),
		],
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

expect {
	over = Canvas.Viewport.{ tx: -35_640.0, ty: 0.0, scale_x: 100.0, scale_y: 1.0 }
	clamped = clamp_series_viewport(over)
	clamped.scale_x == series_max_zoom
		and clamped.tx <= 0.0
		and clamped.tx >= Series.chart_width * (1.0 - series_max_zoom)
}
