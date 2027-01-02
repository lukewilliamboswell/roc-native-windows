import Radix
import engine.EngineHost
import Canvas
import ChartCore
import ChartPicks
import FluentLayout
import FluentOverlays
import FluentTokens
import Format
import Geometry
import Look
import PlotFrame
import ComparisonPlots
import Primitive
import Program
import Signals exposing [Elem, HandlerOf, Signal]
import SignalsUi
import SystemFacts
import Tea
import Viz

## Draw charts in Fluent 2 controls or share a chart plan with other views.
##
## **When to use:** Plot a series, compare values or add a sparkline to a
## table cell. Drawing charts requires no grants.
## **Where to start:** Use `Charts.line_chart` for a series or
## `Charts.sparkline` for a compact trend. To link a bar chart to a table
## or export the same bars as SVG, start with `Charts.bar_plan`.
Charts := [].{

	## Analytical math, scales, ticks, binning, decimation, geometry builders,
	## reactive crosshair/brush state machines, and pure `VectorScene` / SVG export.
	Core : ChartCore

	## Why a comparison was refused. Mismatches point to the first inconsistent balance.
	ComparisonError : ComparisonPlots.Error

	## Two observations for one key. Use a missing value for an unavailable endpoint to keep it out of the change calculation.
	Pair : ComparisonPlots.Pair

	## Label both endpoints and select the row order. The default labels are `Plan` and `Forecast`.
	PairProps : ComparisonPlots.PairProps

	## Express an opening balance, signed change, subtotal or closing balance in integer minor units.
	BridgeStep : ComparisonPlots.Step

	## List steps in calculation order. Set `decimals` to the number of fractional digits in the displayed amount.
	BridgeProps : ComparisonPlots.BridgeProps

	## Signal-context display properties for [Charts.signals_view].
	Props(ctx) : Viz.Props(ctx)

	## TEA display properties for [Charts.tea_view].
	TeaProps(msg) : Viz.TeaProps(msg)

	## Render a chart [Viz.Plan] inside a Signals UI view.
	signals_view : Props(ctx) -> Elem(ctx)
	signals_view = Viz.signals_view

	## Render a pure chart [Viz.Plan] inside a TEA `view`.
	tea_view : Viz.Plan, TeaProps(msg) -> Tea.View(msg)
	tea_view = Viz.tea_view

	## Prepare a keyed paired-dot comparison for Viz.view or Viz.svg.
	dumbbell : PairProps -> Try(Viz.Plan, ComparisonError)
	dumbbell = ComparisonPlots.dumbbell

	## Compare endpoints on parallel axes.
	slope : PairProps -> Try(Viz.Plan, ComparisonError)
	slope = ComparisonPlots.slope

	## End a zero-based stem at the second observation.
	lollipop : PairProps -> Try(Viz.Plan, ComparisonError)
	lollipop = ComparisonPlots.lollipop

	## Plot signed changes around zero.
	variance : PairProps -> Try(Viz.Plan, ComparisonError)
	variance = ComparisonPlots.variance

	## Rank the second observation from highest to lowest.
	ranking : PairProps -> Try(Viz.Plan, ComparisonError)
	ranking = ComparisonPlots.ranking

	## Draw a financial bridge in minor units. All declared balances must reconcile.
	bridge : BridgeProps -> Try(Viz.Plan, ComparisonError)
	bridge = ComparisonPlots.bridge

	# --- Shared Behavior & Composition Types ---

	## Minimum and maximum zoom factor bounds for interactive chart viewports.
	ZoomBounds := {
		min : F32 ?? 1.0,
		max : F32 ?? 64.0,
	}.{
		is_eq : _
	}

	## Zoom interaction policy for a core chart.
	ChartZoom : [NoZoom, ZoomX(ZoomBounds), ZoomXY(ZoomBounds)]

	## Rectangular brush drag interaction policy for a core chart.
	ChartBrush : [NoBrush, BrushX, BrushXY, ShiftBrushX, ShiftBrushXY]

	## Unresolvable activations leave the previous selection up to the caller.
	ActivationError : ChartPicks.Error

	## Associate a custom plot layer with one semantic pick per drawn mark.
	LayerPicks : ChartPicks.Layer

	## Shared interactive chrome, viewport, brush, crosshair, locale, and export
	## options accepted by every core chart.
	ChartBehavior(ctx) := {
		tooltip : [NoTooltip, CrosshairTooltip, MarkTooltip] ?? CrosshairTooltip,
		zoom : ChartZoom ?? NoZoom,
		brush : ChartBrush ?? NoBrush,
		viewport : [UncontrolledViewport, ControlledViewport({ value : Signal(ctx, Canvas.Viewport), on_change : HandlerOf(ctx, Canvas.Viewport) })] ?? UncontrolledViewport,
		crosshair : [LocalCrosshair, SharedCrosshair({ value : Signal(ctx, ChartCore.CrosshairState), on_change : HandlerOf(ctx, ChartCore.CrosshairState) })] ?? LocalCrosshair,
		on_brush : [NoHandler, Handle(HandlerOf(ctx, ChartCore.BrushRange))] ?? NoHandler,

		## Increment when the underlying observations or group membership change.
		revision : Signal(ctx, U64) ?? Signals.const(0),
		on_select_mark : [NoHandler, Handle(HandlerOf(ctx, Try(Viz.Pick, ActivationError)))] ?? NoHandler,
		locale : Signal(ctx, Format.LocaleInfo) ?? Signals.const(Format.en_us),
		a11y_threshold : U32 ?? 500,
		reference : Str ?? "",
		test_id : Str ?? "",
	}

	## Escape hatch for injecting custom [Canvas.Layer] entries below data, above
	## data, or in screen-space overlay order inside any chart.
	ExtraLayer(ctx) := {
		slot : [BelowData, AboveData, ScreenOverlay] ?? AboveData,
		layer : Canvas.Layer(ctx),
	}

	# --- 5 Micro-Charts ---

	## Props for [Charts.sparkline].
	SparklineProps(ctx) := {
		values : Signal(ctx, List(F64)),
		width : Look.Width ?? Fixed(96),
		height : U32 ?? 28,
		color_token : Str ?? "@viz.5",
		area_fill : Bool ?? Bool.True,
		show_last_dot : Bool ?? Bool.True,
		curve : ChartCore.CurveKind ?? LinearCurve,
		reference_value : [NoRef, Ref(F64)] ?? NoRef,
		description : FluentLayout.GraphicDescription(ctx) ?? Decorative,
	}

	## Compact inline trend line with optional vertical alpha gradient fill,
	## terminal marker dot, and optional reference hairline.
	sparkline : SparklineProps(ctx) -> Elem(ctx)
	sparkline = |props| {
		h_dip = props.height.max(12).to_f32()
		if !needs_responsive_size(props.width, Fixed(props.height)) {
			build_sparkline_view(
				Signals.const(width_dip_hint(props.width, 96.0)),
				NoHandler,
				props.values,
				props.description,
				props.width,
				props.height,
				props.color_token,
				props.area_fill,
				props.show_last_dot,
				props.curve,
				props.reference_value,
			)
		} else {
			Signals.state(
				initial_chart_size,
				|sz| {
					w_sig = sz.signal().map(
						|measured| resolve_chart_dims(props.width, Fixed(props.height), 96.0, h_dip, measured).width,
					)
					build_sparkline_view(
						w_sig,
						Handle(sz.set_value(update_chart_size)),
						props.values.lift(),
						lift_description(props.description),
						props.width,
						props.height,
						props.color_token,
						props.area_fill,
						props.show_last_dot,
						props.curve,
						props.reference_value,
					)
				},
			)
		}
	}

	## Props for [Charts.spark_bar].
	SparkBarProps(ctx) := {
		values : Signal(ctx, List(F64)),
		width : Look.Width ?? Fixed(96),
		height : U32 ?? 28,
		color_token : Str ?? "@viz.5",
		highlight_max : Bool ?? Bool.False,
		gap_dip : F32 ?? 1.5,
		description : FluentLayout.GraphicDescription(ctx) ?? Decorative,
	}

	## Compact vertical mini-bar strip with an optional accent highlight on the
	## maximum bar (`highlight_max`).
	spark_bar : SparkBarProps(ctx) -> Elem(ctx)
	spark_bar = |props| {
		w_dip = width_dip_hint(props.width, 96.0)
		h_dip = props.height.max(12).to_f32()
		bars = props.values.map(|vals| compute_spark_bars(vals, w_dip, h_dip, props.gap_dip, props.color_token, props.highlight_max))
		Canvas.view(
			{
				description: props.description,
				width: props.width,
				height: Fixed(props.height),
				world: Signals.const(Canvas.world_rect(0.0, 0.0, w_dip, h_dip)),
				fit: Fill,
			},
			[
				Primitive.LayerProps.{
					key: "spark-bars",
					kind: Rects({
						x: bars.map(|b| b.x),
						y: PerMark(bars.map(|b| b.y)),
						w: PerMark(bars.map(|b| b.w)),
						h: PerMark(bars.map(|b| b.h)),
					}),
					fill: PerMark(bars.map(|b| b.fills)),
					rect_radius: 1.0,
				},
			],
		)
	}

	## Props for [Charts.bullet_chart].
	BulletProps(ctx) := {
		value : Signal(ctx, F64),
		target : Signal(ctx, F64),
		ranges : List(F64),
		width : Look.Width ?? Fill,
		height : U32 ?? 24,
		tone_token : Str ?? "@viz.5",
		label : Signal(ctx, Str),
	}

	## Stephen Few bullet graph with qualitative background bands (`@viz.seq.1..3`),
	## an actual value bar, and a 2 DIP target tick mark.
	bullet_chart : BulletProps(ctx) -> Elem(ctx)
	bullet_chart = |props| {
		w_dip = width_dip_hint(props.width, 200.0)
		h_dip = props.height.max(14).to_f32()
		state = { val: props.value, tgt: props.target }.Signals.Signal.map(
			|{ val, tgt }| compute_bullet(val, tgt, props.ranges, w_dip, h_dip, props.tone_token),
		)
		Canvas.view(
			{
				description: Described({ label: props.label }),
				width: props.width,
				height: Fixed(props.height),
				world: Signals.const(Canvas.world_rect(0.0, 0.0, w_dip, h_dip)),
				fit: Fill,
			},
			[
				Primitive.LayerProps.{
					key: "bullet-ranges",
					kind: Rects({
						x: state.map(|s| s.range_x),
						y: Same(Signals.const(2.0)),
						w: PerMark(state.map(|s| s.range_w)),
						h: Same(Signals.const((h_dip - 4.0).max(4.0))),
					}),
					fill: PerMark(state.map(|s| s.range_fills)),
					rect_radius: 2.0,
				},
				Primitive.LayerProps.{
					key: "bullet-value",
					kind: Rects({
						x: Signals.const([0.0]),
						y: Same(Signals.const(h_dip * 0.28)),
						w: PerMark(state.map(|s| [s.val_w])),
						h: Same(Signals.const((h_dip * 0.44).max(4.0))),
					}),
					fill: Same(Signals.const(Token(props.tone_token))),
					rect_radius: 1.5,
				},
				Primitive.LayerProps.{
					key: "bullet-target",
					kind: Lines({
						x: state.map(|s| [s.tgt_x, s.tgt_x]),
						y: Signals.const([2.0, (h_dip - 2.0).max(2.0)]),
						runs: Signals.const([2.U32]),
					}),
					stroke: Same(Signals.const(Token("@viz.title"))),
					stroke_width: Same(Signals.const(2.0)),
				},
			],
		)
	}

	## Props for [Charts.mini_histogram].
	MiniHistogramProps(ctx) := {
		values : Signal(ctx, List(F64)),
		bins : U64 ?? 12,
		width : Look.Width ?? Fixed(120),
		height : U32 ?? 32,
		color_token : Str ?? "@viz.5",
		description : FluentLayout.GraphicDescription(ctx) ?? Decorative,
	}

	## Compact distribution preview built on `Charts.Core.histogram_bins`.
	mini_histogram : MiniHistogramProps(ctx) -> Elem(ctx)
	mini_histogram = |props| {
		counts = props.values.map(
			|vals| ChartCore.histogram_bins(vals, { rule: FixedCount(props.bins.max(1)) }).map(|b| b.count.to_f64()),
		)
		Charts.spark_bar({
			values: counts,
			width: props.width,
			height: props.height,
			color_token: props.color_token,
			gap_dip: 1.0,
			description: props.description,
		})
	}

	## Props for [Charts.win_loss_bars].
	WinLossProps(ctx) := {
		values : Signal(ctx, List(F64)),
		width : Look.Width ?? Fixed(96),
		height : U32 ?? 24,
		positive_token : Str ?? "@viz.positive",
		negative_token : Str ?? "@viz.negative",
		description : FluentLayout.GraphicDescription(ctx) ?? Decorative,
	}

	## Equal-height gain/loss bars straddling a center zero baseline.
	win_loss_bars : WinLossProps(ctx) -> Elem(ctx)
	win_loss_bars = |props| {
		w_dip = width_dip_hint(props.width, 96.0)
		h_dip = props.height.max(12).to_f32()
		mid_y = h_dip * 0.5
		bars = props.values.map(|vals| compute_win_loss(vals, w_dip, h_dip, props.positive_token, props.negative_token))
		Canvas.view(
			{
				description: props.description,
				width: props.width,
				height: Fixed(props.height),
				world: Signals.const(Canvas.world_rect(0.0, 0.0, w_dip, h_dip)),
				fit: Fill,
			},
			[
				Primitive.LayerProps.{
					key: "win-loss-zero",
					kind: Lines({
						x: Signals.const([0.0, w_dip]),
						y: Signals.const([mid_y, mid_y]),
						runs: Signals.const([2.U32]),
					}),
					stroke: Same(Signals.const(Token("@viz.axis"))),
					stroke_width: Same(Signals.const(1.0)),
				},
				Primitive.LayerProps.{
					key: "win-loss-bars",
					kind: Rects({
						x: bars.map(|b| b.x),
						y: PerMark(bars.map(|b| b.y)),
						w: PerMark(bars.map(|b| b.w)),
						h: PerMark(bars.map(|b| b.h)),
					}),
					fill: PerMark(bars.map(|b| b.fills)),
					rect_radius: 1.0,
				},
			],
		)
	}

	# --- Core Chart 1: Line Chart ---

	## One series in a [Charts.line_chart] or [Charts.area_chart].
	LineSeries := {
		key : Str,
		label : Str,
		points : List(ChartCore.Point2),
		token : Str ?? "",
		dash : List(F32) ?? [],
		show_points : Bool ?? Bool.False,
	}.{
		is_eq : _
	}

	## Horizontal or vertical reference guideline overlaid on a chart.
	ReferenceLine := {
		axis : [XRef, YRef],
		value : F64,
		label : Str ?? "",
		token : Str ?? "@viz.axis",
		dash : List(F32) ?? [4.0, 3.0],
	}.{
		is_eq : _
	}

	## Shaded threshold band overlaid behind data marks.
	ReferenceBand := {
		axis : [XBand, YBand],
		from : F64,
		to : F64,
		token : Str ?? "@viz.brush.fill",
	}.{
		is_eq : _
	}

	## Decimation policy for high-density line series.
	DecimatePolicy : [AutoDecimate, FixedDecimate(ChartCore.DecimateMode), NoDecimate]

	## Props for [Charts.line_chart].
	LineChartProps(ctx) := {
		series : Signal(ctx, List(LineSeries)),
		description : FluentLayout.GraphicDescription(ctx),
		width : Look.Width ?? Fill,
		height : Look.SizeSpec ?? Fixed(280),
		x_scale : [NumericX, TimeX] ?? NumericX,
		y_scale : [LinearY, LogY] ?? LinearY,
		x_title : Str ?? "",
		y_title : Str ?? "",
		curve : ChartCore.CurveKind ?? LinearCurve,
		decimate : DecimatePolicy ?? AutoDecimate,
		reference_lines : List(ReferenceLine) ?? [],
		reference_bands : List(ReferenceBand) ?? [],
		visibility : Signal(ctx, ChartCore.SeriesVisibility) ?? Signals.const(ChartCore.SeriesVisibility.all_visible),
		behavior : ChartBehavior(ctx) ?? {},
		extra_layers : List(ExtraLayer(ctx)) ?? [],
	}

	## Multi-series line chart with numeric or UTC time X-axis, linear or log Y-axis,
	## automatic LTTB/MinMax decimation, reference bands/lines, `@viz.1..8` styling,
	## and WCAG redundant dashes.
	line_chart : LineChartProps(ctx) -> Elem(ctx)
	line_chart = |props| {
		make_frame = |w_dip, h_dip| ChartCore.PlotFrame.compute({
			width: w_dip,
			height: h_dip,
			has_x_title: !props.x_title.is_empty(),
			has_y_title: !props.y_title.is_empty(),
		})
		extra_specs = props.extra_layers.map(compile_extra_layer)
		if !needs_responsive_size(props.width, props.height) {
			frame = make_frame(width_dip_hint(props.width, 640.0), height_dip_hint(props.height, 280.0))
			build_line_chart_view(
				Signals.const(frame),
				NoHandler,
				props.series,
				props.visibility,
				props.description,
				props.width,
				props.height,
				props.x_scale,
				props.y_scale,
				props.x_title,
				props.y_title,
				props.curve,
				props.decimate,
				props.reference_lines,
				props.reference_bands,
				props.behavior,
				extra_specs,
			)
		} else {
			Signals.state(
				initial_chart_size,
				|sz| {
					frame_sig = sz.signal().map(
						|measured| {
							dims = resolve_chart_dims(props.width, props.height, 640.0, 280.0, measured)
							make_frame(dims.width, dims.height)
						},
					)
					build_line_chart_view(
						frame_sig,
						Handle(sz.set_value(update_chart_size)),
						props.series.lift(),
						props.visibility.lift(),
						lift_description(props.description),
						props.width,
						props.height,
						props.x_scale,
						props.y_scale,
						props.x_title,
						props.y_title,
						props.curve,
						props.decimate,
						props.reference_lines,
						props.reference_bands,
						lift_behavior(props.behavior),
						extra_specs.map(lift_extra_layer),
					)
				},
			)
		}
	}

	# --- Core Chart 2: Area Chart ---

	## Stacking mode for [Charts.area_chart].
	AreaStack : [OverlapArea, StackedArea, NormalizedPercentArea]

	## Props for [Charts.area_chart].
	AreaChartProps(ctx) := {
		series : Signal(ctx, List(LineSeries)),
		description : FluentLayout.GraphicDescription(ctx),
		width : Look.Width ?? Fill,
		height : Look.SizeSpec ?? Fixed(280),
		x_scale : [NumericX, TimeX] ?? NumericX,
		stack : AreaStack ?? OverlapArea,
		gradient_fill : Bool ?? Bool.True,
		curve : ChartCore.CurveKind ?? LinearCurve,
		x_title : Str ?? "",
		y_title : Str ?? "",
		visibility : Signal(ctx, ChartCore.SeriesVisibility) ?? Signals.const(ChartCore.SeriesVisibility.all_visible),
		behavior : ChartBehavior(ctx) ?? {},
		extra_layers : List(ExtraLayer(ctx)) ?? [],
	}

	## Overlapping, stacked, or 100%-normalized area chart with theme-reactive
	## alpha fills and 2 DIP top boundary strokes.
	area_chart : AreaChartProps(ctx) -> Elem(ctx)
	area_chart = |props| {
		make_frame = |w_dip, h_dip| ChartCore.PlotFrame.compute({
			width: w_dip,
			height: h_dip,
			has_x_title: !props.x_title.is_empty(),
			has_y_title: !props.y_title.is_empty(),
		})
		extra_specs = props.extra_layers.map(compile_extra_layer)
		if !needs_responsive_size(props.width, props.height) {
			frame = make_frame(width_dip_hint(props.width, 640.0), height_dip_hint(props.height, 280.0))
			build_area_chart_view(
				Signals.const(frame),
				NoHandler,
				props.series,
				props.visibility,
				props.description,
				props.width,
				props.height,
				props.x_scale,
				props.stack,
				props.gradient_fill,
				props.curve,
				props.x_title,
				props.y_title,
				props.behavior,
				extra_specs,
			)
		} else {
			Signals.state(
				initial_chart_size,
				|sz| {
					frame_sig = sz.signal().map(
						|measured| {
							dims = resolve_chart_dims(props.width, props.height, 640.0, 280.0, measured)
							make_frame(dims.width, dims.height)
						},
					)
					build_area_chart_view(
						frame_sig,
						Handle(sz.set_value(update_chart_size)),
						props.series.lift(),
						props.visibility.lift(),
						lift_description(props.description),
						props.width,
						props.height,
						props.x_scale,
						props.stack,
						props.gradient_fill,
						props.curve,
						props.x_title,
						props.y_title,
						lift_behavior(props.behavior),
						extra_specs.map(lift_extra_layer),
					)
				},
			)
		}
	}

	# --- Core Chart 3: Bar Chart ---

	## One categorical bar series in [Charts.bar_chart].
	BarSeries := {
		key : Str,
		label : Str,
		values : List(F64),
		token : Str ?? "",
	}.{
		is_eq : _
	}

	## Bar orientation: vertical columns or horizontal bars.
	BarOrientation : [VerticalBars, HorizontalBars]

	## Multi-series bar arrangement: side-by-side, stacked, or 100%-normalized.
	BarLayout : [GroupedBars, StackedBars, NormalizedBars]

	## Props for [Charts.bar_chart].
	BarChartProps(ctx) := {
		## Highlight a full row for Entity or one series within that row for Part.
		highlight : [NoHighlight, Highlight(Signal(ctx, Viz.Pick))] ?? NoHighlight,
		category_keys : Signal(ctx, List(Str)) ?? Signals.const([]),
		categories : Signal(ctx, List(Str)),
		series : Signal(ctx, List(BarSeries)),
		description : FluentLayout.GraphicDescription(ctx),
		width : Look.Width ?? Fill,
		height : Look.SizeSpec ?? Fixed(280),
		orientation : BarOrientation ?? VerticalBars,
		layout : BarLayout ?? GroupedBars,
		corner_radius : F32 ?? 3.0,
		show_value_labels : Bool ?? Bool.False,
		x_title : Str ?? "",
		y_title : Str ?? "",
		visibility : Signal(ctx, ChartCore.SeriesVisibility) ?? Signals.const(ChartCore.SeriesVisibility.all_visible),
		behavior : ChartBehavior(ctx) ?? {},
		extra_layers : List(ExtraLayer(ctx)) ?? [],
	}

	## Grouped, stacked, or normalized vertical/horizontal bar chart with rounded
	## corners, hover emphasis, and optional tabular value labels.
	bar_chart : BarChartProps(ctx) -> Elem(ctx)
	bar_chart = |props| {
		make_frame = |w_dip, h_dip| bar_frame(w_dip, h_dip, props.orientation, !props.x_title.is_empty(), !props.y_title.is_empty())
		extra_specs = props.extra_layers.map(compile_extra_layer)
		if !needs_responsive_size(props.width, props.height) {
			frame = make_frame(width_dip_hint(props.width, 640.0), height_dip_hint(props.height, 280.0))
			build_bar_chart_view(
				Signals.const(frame),
				NoHandler,
				props.categories,
				props.category_keys,
				props.highlight,
				props.series,
				props.visibility,
				props.description,
				props.width,
				props.height,
				props.orientation,
				props.layout,
				props.corner_radius,
				props.show_value_labels,
				props.x_title,
				props.y_title,
				props.behavior,
				extra_specs,
			)
		} else {
			Signals.state(
				initial_chart_size,
				|sz| {
					frame_sig = sz.signal().map(
						|measured| {
							dims = resolve_chart_dims(props.width, props.height, 640.0, 280.0, measured)
							make_frame(dims.width, dims.height)
						},
					)
					build_bar_chart_view(
						frame_sig,
						Handle(sz.set_value(update_chart_size)),
						props.categories.lift(),
						props.category_keys.lift(),
						match props.highlight {
							NoHighlight => NoHighlight
							Highlight(s) => Highlight(s.lift())
						},
						props.series.lift(),
						props.visibility.lift(),
						lift_description(props.description),
						props.width,
						props.height,
						props.orientation,
						props.layout,
						props.corner_radius,
						props.show_value_labels,
						props.x_title,
						props.y_title,
						lift_behavior(props.behavior),
						extra_specs.map(lift_extra_layer),
					)
				},
			)
		}
	}

	# --- Core Chart 4: Histogram ---

	## Frequency or probability-density metric for [Charts.histogram].
	HistogramMetric : [CountMetric, DensityMetric]

	## Props for [Charts.histogram].
	HistogramProps(ctx) := {
		values : Signal(ctx, List(F64)),
		description : FluentLayout.GraphicDescription(ctx),
		width : Look.Width ?? Fill,
		height : Look.SizeSpec ?? Fixed(260),
		binning : ChartCore.BinProps ?? {},
		metric : HistogramMetric ?? CountMetric,
		color_token : Str ?? "@viz.5",
		show_mean_line : Bool ?? Bool.False,
		x_title : Str ?? "",
		y_title : Str ?? "",
		behavior : ChartBehavior(ctx) ?? {},
		extra_layers : List(ExtraLayer(ctx)) ?? [],
	}

	## Frequency or probability-density histogram built on `Charts.Core.histogram_bins`
	## with an optional vertical mean indicator line.
	histogram : HistogramProps(ctx) -> Elem(ctx)
	histogram = |props| {
		make_frame = |w_dip, h_dip| ChartCore.PlotFrame.compute({
			width: w_dip,
			height: h_dip,
			has_x_title: !props.x_title.is_empty(),
			has_y_title: !props.y_title.is_empty(),
		})
		extra_specs = props.extra_layers.map(compile_extra_layer)
		if !needs_responsive_size(props.width, props.height) {
			frame = make_frame(width_dip_hint(props.width, 640.0), height_dip_hint(props.height, 260.0))
			build_histogram_view(
				Signals.const(frame),
				NoHandler,
				props.values,
				props.description,
				props.width,
				props.height,
				props.binning,
				props.metric,
				props.color_token,
				props.show_mean_line,
				props.x_title,
				props.y_title,
				props.behavior,
				extra_specs,
			)
		} else {
			Signals.state(
				initial_chart_size,
				|sz| {
					frame_sig = sz.signal().map(
						|measured| {
							dims = resolve_chart_dims(props.width, props.height, 640.0, 260.0, measured)
							make_frame(dims.width, dims.height)
						},
					)
					build_histogram_view(
						frame_sig,
						Handle(sz.set_value(update_chart_size)),
						props.values.lift(),
						lift_description(props.description),
						props.width,
						props.height,
						props.binning,
						props.metric,
						props.color_token,
						props.show_mean_line,
						props.x_title,
						props.y_title,
						lift_behavior(props.behavior),
						extra_specs.map(lift_extra_layer),
					)
				},
			)
		}
	}

	# --- Core Charts 5 & 6: Scatter Plot & Bubble Chart ---

	## One datum in a [Charts.scatter_plot] or [Charts.bubble_chart].
	ScatterPoint := {
		x : F64,
		y : F64,
		size : F64 ?? 1.0,
		label : Str ?? "",
	}.{
		is_eq : _
	}

	## One series in a [Charts.scatter_plot] or [Charts.bubble_chart].
	ScatterSeries := {
		## Optional keys in input point order. Without keys the series is selected.
		point_keys : List(Str) ?? [],
		key : Str,
		label : Str,
		points : List(ScatterPoint),
		token : Str ?? "",
		marker : [AutoMarker, FixedMarker(ChartCore.MarkerShape)] ?? AutoMarker,
	}.{
		is_eq : _
	}

	## Props for [Charts.scatter_plot].
	ScatterPlotProps(ctx) := {
		series : Signal(ctx, List(ScatterSeries)),
		description : FluentLayout.GraphicDescription(ctx),
		width : Look.Width ?? Fill,
		height : Look.SizeSpec ?? Fixed(280),
		point_size_dip : F32 ?? 7.0,
		show_trendline : Bool ?? Bool.False,
		show_point_labels : Bool ?? Bool.False,
		x_title : Str ?? "",
		y_title : Str ?? "",
		visibility : Signal(ctx, ChartCore.SeriesVisibility) ?? Signals.const(ChartCore.SeriesVisibility.all_visible),
		behavior : ChartBehavior(ctx) ?? {},
		extra_layers : List(ExtraLayer(ctx)) ?? [],
	}

	## Multi-series scatter plot using GPU-cached `Symbols` layers, distinct WCAG
	## marker shapes per series, and optional ordinary least-squares trendline.
	scatter_plot : ScatterPlotProps(ctx) -> Elem(ctx)
	scatter_plot = |props|
		render_scatter_or_bubble(
			props.series,
			props.description,
			props.width,
			props.height,
			(props.point_size_dip, props.point_size_dip),
			Bool.False,
			props.show_trendline,
			props.show_point_labels,
			props.x_title,
			props.y_title,
			props.visibility,
			props.behavior,
			props.extra_layers,
		)

	## Props for [Charts.bubble_chart].
	BubbleChartProps(ctx) := {
		series : Signal(ctx, List(ScatterSeries)),
		description : FluentLayout.GraphicDescription(ctx),
		width : Look.Width ?? Fill,
		height : Look.SizeSpec ?? Fixed(280),
		size_range_dip : (F32, F32) ?? (6.0, 26.0),
		show_trendline : Bool ?? Bool.False,
		show_point_labels : Bool ?? Bool.False,
		x_title : Str ?? "",
		y_title : Str ?? "",
		visibility : Signal(ctx, ChartCore.SeriesVisibility) ?? Signals.const(ChartCore.SeriesVisibility.all_visible),
		behavior : ChartBehavior(ctx) ?? {},
		extra_layers : List(ExtraLayer(ctx)) ?? [],
	}

	## Bubble chart mapping each datum's `size` field into `size_range_dip` using
	## area-proportional square-root scaling and translucent `@viz.*` fills.
	bubble_chart : BubbleChartProps(ctx) -> Elem(ctx)
	bubble_chart = |props|
		render_scatter_or_bubble(
			props.series,
			props.description,
			props.width,
			props.height,
			props.size_range_dip,
			Bool.True,
			props.show_trendline,
			props.show_point_labels,
			props.x_title,
			props.y_title,
			props.visibility,
			props.behavior,
			props.extra_layers,
		)

	# --- Core Charts 7 & 8: Donut Chart & Pie Chart ---

	## One slice in a [Charts.donut_chart] or [Charts.pie_chart].
	PieSlice := {
		key : Str,
		label : Str,
		value : F64,
		token : Str ?? "",
	}.{
		is_eq : _
	}

	## Optional center KPI callout displayed inside a [Charts.donut_chart].
	CenterKpi(ctx) : [NoCenter, CenterKpi({ value : Signal(ctx, Str), caption : Signal(ctx, Str) })]

	## Props for [Charts.donut_chart].
	DonutChartProps(ctx) := {
		slices : Signal(ctx, List(PieSlice)),
		description : FluentLayout.GraphicDescription(ctx),
		width : Look.Width ?? Fill,
		height : Look.SizeSpec ?? Fixed(260),
		inner_ratio : F32 ?? 0.62,
		pad_angle : F32 ?? 0.015,
		corner_radius : F32 ?? 3.0,
		center_kpi : CenterKpi(ctx) ?? NoCenter,
		behavior : ChartBehavior(ctx) ?? {},
		extra_layers : List(ExtraLayer(ctx)) ?? [],
	}

	## Annular donut chart with padded rounded slices, hover highlight, and
	## optional center KPI value/caption readout.
	donut_chart : DonutChartProps(ctx) -> Elem(ctx)
	donut_chart = |props| {
		make_frame = |w_dip, h_dip| ChartCore.PlotFrame.{
			width: w_dip,
			height: h_dip,
			margins: ChartCore.Margins.{ top: 12.0, right: 12.0, bottom: 12.0, left: 12.0 },
			plot: ChartCore.PlotRect.{ x: 12.0, y: 12.0, w: (w_dip - 24.0).max(1.0), h: (h_dip - 24.0).max(1.0) },
		}
		extra_specs = props.extra_layers.map(compile_extra_layer)
		if !needs_responsive_size(props.width, props.height) {
			frame = make_frame(width_dip_hint(props.width, 320.0), height_dip_hint(props.height, 260.0))
			build_donut_chart_view(
				Signals.const(frame),
				NoHandler,
				props.slices,
				props.description,
				props.width,
				props.height,
				props.inner_ratio,
				props.pad_angle,
				props.corner_radius,
				props.center_kpi,
				props.behavior,
				extra_specs,
			)
		} else {
			Signals.state(
				initial_chart_size,
				|sz| {
					frame_sig = sz.signal().map(
						|measured| {
							dims = resolve_chart_dims(props.width, props.height, 320.0, 260.0, measured)
							make_frame(dims.width, dims.height)
						},
					)
					build_donut_chart_view(
						frame_sig,
						Handle(sz.set_value(update_chart_size)),
						props.slices.lift(),
						lift_description(props.description),
						props.width,
						props.height,
						props.inner_ratio,
						props.pad_angle,
						props.corner_radius,
						lift_center_kpi(props.center_kpi),
						lift_behavior(props.behavior),
						extra_specs.map(lift_extra_layer),
					)
				},
			)
		}
	}

	## Props for [Charts.pie_chart].
	PieChartProps(ctx) := {
		slices : Signal(ctx, List(PieSlice)),
		description : FluentLayout.GraphicDescription(ctx),
		width : Look.Width ?? Fill,
		height : Look.SizeSpec ?? Fixed(260),
		pad_angle : F32 ?? 0.01,
		behavior : ChartBehavior(ctx) ?? {},
		extra_layers : List(ExtraLayer(ctx)) ?? [],
	}

	## Solid circular pie chart built on [Charts.donut_chart].
	pie_chart : PieChartProps(ctx) -> Elem(ctx)
	pie_chart = |props|
		Charts.donut_chart({
			slices: props.slices,
			description: props.description,
			width: props.width,
			height: props.height,
			inner_ratio: 0.0,
			pad_angle: props.pad_angle,
			corner_radius: 0.0,
			center_kpi: NoCenter,
			behavior: props.behavior,
			extra_layers: props.extra_layers,
		})

	# --- Core Chart 9: Heatmap Matrix ---

	## Color ramp mode for [Charts.heatmap_matrix].
	HeatmapRamp : [SequentialRamp, DivergingRamp(F64)]

	## Props for [Charts.heatmap_matrix].
	HeatmapProps(ctx) := {
		x_labels : Signal(ctx, List(Str)),
		y_labels : Signal(ctx, List(Str)),
		cells : Signal(ctx, List(List(F64))),
		description : FluentLayout.GraphicDescription(ctx),
		width : Look.Width ?? Fill,
		height : Look.SizeSpec ?? Fixed(280),
		ramp : HeatmapRamp ?? SequentialRamp,
		show_cell_values : Bool ?? Bool.True,
		behavior : ChartBehavior(ctx) ?? {},
		extra_layers : List(ExtraLayer(ctx)) ?? [],
	}

	## 2D matrix heatmap using Fluent 5-step sequential (`@viz.seq.1..5`) or
	## diverging (`@viz.div.1..5`) ramps with optional tabular cell value labels.
	heatmap_matrix : HeatmapProps(ctx) -> Elem(ctx)
	heatmap_matrix = |props| {
		make_frame = |w_dip, h_dip| ChartCore.PlotFrame.compute({
			width: w_dip,
			height: h_dip,
			margins: ChartCore.Margins.{ left: 72.0, bottom: 38.0 },
		})
		extra_specs = props.extra_layers.map(compile_extra_layer)
		if !needs_responsive_size(props.width, props.height) {
			frame = make_frame(width_dip_hint(props.width, 520.0), height_dip_hint(props.height, 280.0))
			build_heatmap_view(
				Signals.const(frame),
				NoHandler,
				props.x_labels,
				props.y_labels,
				props.cells,
				props.description,
				props.width,
				props.height,
				props.ramp,
				props.show_cell_values,
				props.behavior,
				extra_specs,
			)
		} else {
			Signals.state(
				initial_chart_size,
				|sz| {
					frame_sig = sz.signal().map(
						|measured| {
							dims = resolve_chart_dims(props.width, props.height, 520.0, 280.0, measured)
							make_frame(dims.width, dims.height)
						},
					)
					build_heatmap_view(
						frame_sig,
						Handle(sz.set_value(update_chart_size)),
						props.x_labels.lift(),
						props.y_labels.lift(),
						props.cells.lift(),
						lift_description(props.description),
						props.width,
						props.height,
						props.ramp,
						props.show_cell_values,
						lift_behavior(props.behavior),
						extra_specs.map(lift_extra_layer),
					)
				},
			)
		}
	}

	# --- Core Chart 10: Waterfall Chart ---

	## Step contribution kind in a [Charts.waterfall_chart].
	WaterfallKind : [Delta(F64), Subtotal, Total]

	## One step in a [Charts.waterfall_chart].
	WaterfallStep := {
		key : Str ?? "",
		label : Str,
		kind : WaterfallKind,
	}.{
		is_eq : _
	}

	## Props for [Charts.waterfall_chart].
	WaterfallProps(ctx) := {
		steps : Signal(ctx, List(WaterfallStep)),
		description : FluentLayout.GraphicDescription(ctx),
		width : Look.Width ?? Fill,
		height : Look.SizeSpec ?? Fixed(280),
		show_connectors : Bool ?? Bool.True,
		show_value_labels : Bool ?? Bool.True,
		y_title : Str ?? "",
		behavior : ChartBehavior(ctx) ?? {},
		extra_layers : List(ExtraLayer(ctx)) ?? [],
	}

	## Financial / bridge waterfall chart showing running totals with `@viz.positive`,
	## `@viz.negative`, and `@viz.5` total columns plus optional dashed connectors.
	waterfall_chart : WaterfallProps(ctx) -> Elem(ctx)
	waterfall_chart = |props| {
		make_frame = |w_dip, h_dip| ChartCore.PlotFrame.compute({
			width: w_dip,
			height: h_dip,
			has_y_title: !props.y_title.is_empty(),
		})
		extra_specs = props.extra_layers.map(compile_extra_layer)
		if !needs_responsive_size(props.width, props.height) {
			frame = make_frame(width_dip_hint(props.width, 640.0), height_dip_hint(props.height, 280.0))
			build_waterfall_view(
				Signals.const(frame),
				NoHandler,
				props.steps,
				props.description,
				props.width,
				props.height,
				props.show_connectors,
				props.show_value_labels,
				props.y_title,
				props.behavior,
				extra_specs,
			)
		} else {
			Signals.state(
				initial_chart_size,
				|sz| {
					frame_sig = sz.signal().map(
						|measured| {
							dims = resolve_chart_dims(props.width, props.height, 640.0, 280.0, measured)
							make_frame(dims.width, dims.height)
						},
					)
					build_waterfall_view(
						frame_sig,
						Handle(sz.set_value(update_chart_size)),
						props.steps.lift(),
						lift_description(props.description),
						props.width,
						props.height,
						props.show_connectors,
						props.show_value_labels,
						props.y_title,
						lift_behavior(props.behavior),
						extra_specs.map(lift_extra_layer),
					)
				},
			)
		}
	}

	# --- Core Chart 11: Box Plot ---

	## Named sample distribution for one group in [Charts.box_plot].
	BoxGroup := {
		key : Str ?? "",
		label : Str,
		values : List(F64),
	}.{
		is_eq : _
	}

	## Tukey five-number summary + outliers computed by [Charts.compute_box_summary].
	BoxSummary := {
		min_whisker : F64,
		q1 : F64,
		median : F64,
		q3 : F64,
		max_whisker : F64,
		outliers : List(F64),
		count : U64,
	}.{
		is_eq : _
	}

	## Compute Tukey Q1/median/Q3, 1.5×IQR whiskers, and outliers from finite values.
	compute_box_summary : List(F64) -> Try(BoxSummary, [Empty])
	compute_box_summary = |raw| {
		finite = raw.keep_if(|v| v.is_finite())
		if finite.is_empty() {
			return Err(Empty)
		}
		sorted = Radix.order(finite, Radix.float)
		q1 = quantile_local(sorted, 0.25)
		med = quantile_local(sorted, 0.5)
		q3 = quantile_local(sorted, 0.75)
		iqr = q3 - q1
		lo_fence = q1 - 1.5 * iqr
		hi_fence = q3 + 1.5 * iqr
		var $min_w = sorted.last() ?? med
		var $max_w = sorted.first() ?? med
		var $outliers = []
		for v in sorted {
			if v < lo_fence or v > hi_fence {
				$outliers = $outliers.append(v)
			} else {
				$min_w = $min_w.min(v)
				$max_w = $max_w.max(v)
			}
		}
		Ok(
			BoxSummary.{
				min_whisker: $min_w,
				q1,
				median: med,
				q3,
				max_whisker: $max_w,
				outliers: $outliers,
				count: sorted.len(),
			},
		)
	}

	## Props for [Charts.box_plot].
	BoxPlotProps(ctx) := {
		groups : Signal(ctx, List(BoxGroup)),
		description : FluentLayout.GraphicDescription(ctx),
		width : Look.Width ?? Fill,
		height : Look.SizeSpec ?? Fixed(280),
		show_outliers : Bool ?? Bool.True,
		y_title : Str ?? "",
		behavior : ChartBehavior(ctx) ?? {},
		extra_layers : List(ExtraLayer(ctx)) ?? [],
	}

	## Tukey box-and-whisker distribution chart computing Q1, median, Q3, 1.5×IQR
	## whiskers, and optional outlier symbols automatically.
	box_plot : BoxPlotProps(ctx) -> Elem(ctx)
	box_plot = |props| {
		make_frame = |w_dip, h_dip| ChartCore.PlotFrame.compute({
			width: w_dip,
			height: h_dip,
			has_y_title: !props.y_title.is_empty(),
		})
		extra_specs = props.extra_layers.map(compile_extra_layer)
		if !needs_responsive_size(props.width, props.height) {
			frame = make_frame(width_dip_hint(props.width, 640.0), height_dip_hint(props.height, 280.0))
			build_box_plot_view(
				Signals.const(frame),
				NoHandler,
				props.groups,
				props.description,
				props.width,
				props.height,
				props.show_outliers,
				props.y_title,
				props.behavior,
				extra_specs,
			)
		} else {
			Signals.state(
				initial_chart_size,
				|sz| {
					frame_sig = sz.signal().map(
						|measured| {
							dims = resolve_chart_dims(props.width, props.height, 640.0, 280.0, measured)
							make_frame(dims.width, dims.height)
						},
					)
					build_box_plot_view(
						frame_sig,
						Handle(sz.set_value(update_chart_size)),
						props.groups.lift(),
						lift_description(props.description),
						props.width,
						props.height,
						props.show_outliers,
						props.y_title,
						lift_behavior(props.behavior),
						extra_specs.map(lift_extra_layer),
					)
				},
			)
		}
	}

	# --- Core Chart 12: Gantt Timeline ---

	## One task or milestone bar in [Charts.gantt_timeline].
	GanttTask := {
		id : U32,
		label : Str,
		start_ms : I64,
		end_ms : I64,
		progress : F32 ?? 0.0,
		group : U64 ?? 0,
		milestone : Bool ?? Bool.False,
	}.{
		is_eq : _
	}

	## Directed dependency arrow between two tasks in [Charts.gantt_timeline].
	GanttDependency := {
		from_id : U32,
		to_id : U32,
	}.{
		is_eq : _
	}

	## Props for [Charts.gantt_timeline].
	GanttProps(ctx) := {
		tasks : Signal(ctx, List(GanttTask)),
		dependencies : List(GanttDependency) ?? [],
		description : FluentLayout.GraphicDescription(ctx),
		width : Look.Width ?? Fill,
		height : Look.SizeSpec ?? Fixed(280),
		behavior : ChartBehavior(ctx) ?? {},
		extra_layers : List(ExtraLayer(ctx)) ?? [],
	}

	## Project schedule timeline with UTC time X-axis, task bars, progress fills,
	## diamond milestones, and directed dependency arrows.
	gantt_timeline : GanttProps(ctx) -> Elem(ctx)
	gantt_timeline = |props| {
		make_frame = |w_dip, h_dip| ChartCore.PlotFrame.compute({
			width: w_dip,
			height: h_dip,
			margins: ChartCore.Margins.{ left: 112.0, bottom: 34.0 },
		})
		extra_specs = props.extra_layers.map(compile_extra_layer)
		if !needs_responsive_size(props.width, props.height) {
			frame = make_frame(width_dip_hint(props.width, 640.0), height_dip_hint(props.height, 280.0))
			build_gantt_view(
				Signals.const(frame),
				NoHandler,
				props.tasks,
				props.dependencies,
				props.description,
				props.width,
				props.height,
				props.behavior,
				extra_specs,
			)
		} else {
			Signals.state(
				initial_chart_size,
				|sz| {
					frame_sig = sz.signal().map(
						|measured| {
							dims = resolve_chart_dims(props.width, props.height, 640.0, 280.0, measured)
							make_frame(dims.width, dims.height)
						},
					)
					build_gantt_view(
						frame_sig,
						Handle(sz.set_value(update_chart_size)),
						props.tasks.lift(),
						props.dependencies,
						lift_description(props.description),
						props.width,
						props.height,
						lift_behavior(props.behavior),
						extra_specs.map(lift_extra_layer),
					)
				},
			)
		}
	}

	# --- Composition Helpers: legend, chart_card, custom_plot ---

	## One item inside [Charts.legend].
	LegendItem := {
		key : Str,
		label : Str,
		token : Str,
		marker : ChartCore.MarkerShape ?? SquareMarker,
		dash : List(F32) ?? [],
	}.{
		is_eq : _
	}

	## Props for [Charts.legend].
	LegendProps(ctx) := {
		items : Signal(ctx, List(LegendItem)),
		visibility : Signal(ctx, ChartCore.SeriesVisibility),
		on_toggle : HandlerOf(ctx, Str),
		on_solo : [NoHandler, Handle(HandlerOf(ctx, Str))] ?? NoHandler,
		orientation : [HorizontalWrap, VerticalList] ?? HorizontalWrap,
	}

	## Interactive Fluent 2 legend rendering `@viz.*` swatches as focusable
	## toggle buttons (`a11y-checked`) that invoke `on_toggle` on click, `Space`,
	## or `Enter`.
	legend : LegendProps(ctx) -> Elem(ctx)
	legend = |props| {
		render_item = |item_entry| {
			item_sig = item_entry.item()
			vis_sig = props.visibility.lift_row()
			is_vis = { item: item_sig, vis: vis_sig }.Signals.Signal.map(
				|{ item, vis }| vis.is_visible(item.key),
			)
			on_click = props.on_toggle.lift_row().from_payload_by(item_sig, |item, _| item.key)
			swatch = Primitive.box(
				{
					layout: Signals.const(Primitive.Layout.{ w: Px(10.0), h: Px(10.0) }),
					paint: { item: item_sig, vis: is_vis }.Signals.Signal.map(
						|{ item, vis }| Primitive.Paint.{
							fill_token: item.token,
							radius: if (item.marker == CircleMarker) 5.0 else 2.0,
							opacity: if (vis) 1.0 else 0.3,
						},
					),
				},
				[],
			)
			label = Primitive.text(
				item_sig.map(|i| i.label),
				{
					style: is_vis.map(
						|vis| Primitive.TextPaint.{
							text_style: "caption",
							text_tone: if (vis) "primary" else "disabled",
						},
					),
				},
			)
			Primitive.box(
				{
					layout: Signals.const(Primitive.Layout.{ dir: Row, align: Center, gap: 6.0, pad: Primitive.edges_xy(8.0, 4.0) }),
					paint: Signals.const(Primitive.Paint.{ radius: 4.0, cursor: Pointer, hover_fill: "@subtle.secondary" }),
					a11y: { item: item_sig, vis: is_vis }.Signals.Signal.map(
						|{ item, vis }| Primitive.A11y.{
							role: Role(Button),
							name: item.label,
							checked: Checked(if (vis) Checked else Unchecked),
						},
					),
					input: {
						focusable: Signals.const(Bool.True),
						on_click: OnClick(on_click),
					},
				},
				[swatch, label],
			)
		}
		each_items = Signals.each(props.items.map(|items| Signals.Rows.distinct(items, |item| item.key)), render_item)
		match props.orientation {
			HorizontalWrap => SignalsUi.wrap({ spacing_x: 6, spacing_y: 4 }, [each_items])
			VerticalList => SignalsUi.vstack({ spacing: 4 }, [each_items])
		}
	}

	## Props for [Charts.chart_card].
	ChartCardProps(ctx) := {
		title : Signal(ctx, Str),
		subtitle : Signal(ctx, Str) ?? Signals.const(""),
		canvas_reference : Str ?? "",
		can_reset_zoom : Signal(ctx, Bool) ?? Signals.const(Bool.False),
		on_reset_zoom : [NoHandler, Handle(HandlerOf(ctx, {}))] ?? NoHandler,
		on_export_svg : [NoHandler, Handle(HandlerOf(ctx, {}))] ?? NoHandler,
		data_table : [NoDataTable, DataTable(Canvas.DataTableProps(ctx))] ?? NoDataTable,
		legend : [NoLegend, Legend(Elem(ctx))] ?? NoLegend,
	}

	## Fluent 2 dashboard chart frame combining a title, optional subtitle,
	## action toolbar (Reset zoom, Copy PNG when `canvas_reference` is set,
	## Export SVG), chart slot, optional legend, and collapsible [Canvas.data_table].
	chart_card : ChartCardProps(ctx), Elem(ctx) -> Elem(ctx)
	chart_card = |props, chart_elem| {
		var $actions = []
		match props.on_reset_zoom {
			NoHandler => {}
			Handle(handler) => {
				$actions = $actions.append(
					SignalsUi.button(
						Signals.const("Reset zoom"),
						{
							on_press: handler.from_payload_by(Signals.const({}), |_, _| {}),
							enabled: props.can_reset_zoom,
							emphasis: Subtle,
						},
					),
				)
			}
		}
		if !props.canvas_reference.is_empty() {
			$actions = $actions.append(
				Signals.state(
					{},
					|local|
						Canvas.copy_button(
							Signals.const("Copy PNG"),
							{
								reference: props.canvas_reference,
								on_result: local.set_value(|_, _| {}),
								emphasis: Subtle,
							},
						),
				),
			)
		}
		match props.on_export_svg {
			NoHandler => {}
			Handle(handler) => {
				$actions = $actions.append(
					SignalsUi.button(
						Signals.const("Export SVG"),
						{
							on_press: handler.from_payload_by(Signals.const({}), |_, _| {}),
							emphasis: Subtle,
						},
					),
				)
			}
		}
		has_subtitle = props.subtitle.map(|s| !s.is_empty())
		titles = SignalsUi.vstack(
			{ spacing: 2 },
			[
				SignalsUi.text_with(props.title, { style: Subtitle }),
				Signals.when(
					has_subtitle,
					|| SignalsUi.text_with(props.subtitle, { style: Caption, tone: SecondaryText }),
					|| SignalsUi.empty(),
				),
			],
		)
		header = SignalsUi.hstack(
			{ spacing: 8, align: Center, justify: SpaceBetween },
			[titles, SignalsUi.hstack({ spacing: 4, align: Center }, $actions)],
		)
		legend_elem = match props.legend {
			NoLegend => SignalsUi.empty()
			Legend(el) => el
		}
		table_section = match props.data_table {
			NoDataTable => SignalsUi.empty()
			DataTable(dt_props) =>
				Signals.state(
					Bool.False,
					|show_table| {
						open_sig = show_table.signal()
						toggle = show_table.set_value(|cur, _| !cur)
						lifted_dt = lift_data_table_props(dt_props)
						SignalsUi.vstack(
							{ spacing: 8, align: Stretch },
							[
								SignalsUi.hstack(
									{ spacing: 4, align: Center },
									[
										SignalsUi.button(
											open_sig.map(|open| if (open) "Hide data table" else "Show data table"),
											{ on_press: toggle, emphasis: Subtle },
										),
									],
								),
								Signals.when(
									open_sig,
									|| Canvas.data_table(lifted_dt),
									|| SignalsUi.empty(),
								),
							],
						)
					},
				)
		}
		SignalsUi.panel(
			{ surface: Elevated, border: Subtle, padding: Uniform(16), width: Fill, radius: 8 },
			SignalsUi.vstack({ spacing: 12, align: Stretch }, [header, chart_elem, legend_elem, table_section]),
		)
	}

	## Props for [Charts.custom_plot].
	CustomPlotProps(ctx) := {
		picks : Signal(ctx, List(LayerPicks)) ?? Signals.const([]),
		description : FluentLayout.GraphicDescription(ctx),
		width : Look.Width ?? Fill,
		height : Look.SizeSpec ?? Fixed(280),
		margins : ChartCore.Margins ?? {},
		x_ticks : Signal(ctx, List(ChartCore.Tick)) ?? Signals.const([]),
		y_ticks : Signal(ctx, List(ChartCore.Tick)) ?? Signals.const([]),
		x_title : Str ?? "",
		y_title : Str ?? "",
		show_axes : Bool ?? Bool.True,
		behavior : ChartBehavior(ctx) ?? {},
		extra_layers : List(ExtraLayer(ctx)) ?? [],
	}

	## Plot-frame container wrapping caller-supplied [Canvas.Layer] entries with
	## optional axes, plot clipping, zoom/brush behavior, and accessibility
	## metadata (for custom charts or packages such as `roc-graph-layout`).
	custom_plot : CustomPlotProps(ctx), List(Canvas.Layer(ctx)) -> Elem(ctx)
	custom_plot = |props, data_layers| {
		w_dip = width_dip_hint(props.width, 640.0)
		h_dip = height_dip_hint(props.height, 280.0)
		frame = ChartCore.PlotFrame.compute({
			width: w_dip,
			height: h_dip,
			margins: props.margins,
			has_x_title: !props.x_title.is_empty(),
			has_y_title: !props.y_title.is_empty(),
		})
		axes =
			if props.show_axes {
				ChartCore.PlotFrame.axis_layers(
					frame,
					{ placement: BottomAxis, title: props.x_title, show_gridlines: Bool.False },
					props.x_ticks,
				)
					.concat(
						ChartCore.PlotFrame.axis_layers(
							frame,
							{ placement: LeftAxis, title: props.y_title, show_gridlines: Bool.True },
							props.y_ticks,
						),
					)
			} else {
				[]
			}
		mount_chart_canvas(frame, props.width, props.height, props.description, props.behavior, data_layers, axes, props.extra_layers, props.picks)
	}

	# --- VectorScene Export Builders (for Charts.Core.emit_svg & roc-pdf) ---

	## Props for [Charts.line_scene].
	LineSceneProps := {
		title : Str,
		description : Str ?? "",
		width : F32 ?? 640.0,
		height : F32 ?? 280.0,
		series : List(LineSeries),
		curve : ChartCore.CurveKind ?? LinearCurve,
	}.{
		is_eq : _
	}

	## Build a signal-free `Charts.Core.VectorScene` for a line chart, ready for
	## `Charts.Core.emit_svg` or `roc-pdf`.
	line_scene : LineSceneProps -> ChartCore.VectorScene
	line_scene = |{ title, description, width, height, series, curve }| {
		frame = ChartCore.PlotFrame.compute({ width, height })
		plot = frame.plot
		(xmin, xmax, ymin, ymax) = series_extents(series, Bool.False)
		x_scale = ChartCore.Scale.build(LinearScale({ min: xmin, max: xmax }), (plot.x.to_f64(), (plot.x + plot.w).to_f64())) ?? fallback_scale()
		y_scale = ChartCore.Scale.build(LinearScale({ min: ymin, max: ymax }), ((plot.y + plot.h).to_f64(), plot.y.to_f64())) ?? fallback_scale()
		var $items = []
		var $clipped = []
		# Gridlines and Y labels
		y_ticks = ChartCore.Scale.ticks(y_scale, 5)
		for tick in y_ticks {
			$items = $items.append(
				ChartCore.VectorItem.VPolyline({
					points: [{ x: plot.x, y: tick.position }, { x: plot.x + plot.w, y: tick.position }],
					paint: ChartCore.VectorPaint.{ stroke: SolidStroke(ChartCore.VectorStroke.{ color: SystemFacts.rgba(0, 0, 0, 24), width: 1.0 }) },
				}),
			)
			$items = $items.append(
				ChartCore.VectorItem.VText(
					ChartCore.VTextProps.{
						x: plot.x - 8.0,
						y: tick.position,
						text: tick.label,
						font_family: "Segoe UI",
						font_size: 11.0,
						color: SystemFacts.rgba(0, 0, 0, 158),
						anchor: Right,
					},
				),
			)
		}
		x_ticks = ChartCore.Scale.ticks(x_scale, 6)
		for tick in x_ticks {
			$items = $items.append(
				ChartCore.VectorItem.VText(
					ChartCore.VTextProps.{
						x: tick.position,
						y: plot.y + plot.h + 10.0,
						text: tick.label,
						font_family: "Segoe UI",
						font_size: 11.0,
						color: SystemFacts.rgba(0, 0, 0, 158),
						anchor: Top,
					},
				),
			)
		}
		var $s_idx = 0.U64
		for s in series {
			ch = ChartCore.series_channel($s_idx)
			mapped = s.points.map(|p| { x: ChartCore.Scale.forward(x_scale, p.x).to_f32_wrap(), y: ChartCore.Scale.forward(y_scale, p.y).to_f32_wrap() })
			els = curve_to_path_local(mapped, curve)
			if !els.is_empty() {
				$clipped = $clipped.append(
					ChartCore.VectorItem.VPath(
						ChartCore.VPathProps.{
							elements: els,
							paint: ChartCore.VectorPaint.{
								stroke: SolidStroke(ChartCore.VectorStroke.{ color: ch.fallback_light, width: 2.0, dash: ch.dash, cap: Round, join: Round }),
							},
						},
					),
				)
			}
			$s_idx = $s_idx + 1
		}
		$items = $items.append(ChartCore.VectorItem.VClipGroup({ clip: plot, children: $clipped }))
		ChartCore.VectorScene.{
			width,
			height,
			title,
			description,
			background: SolidBg(SystemFacts.rgb(255, 255, 255)),
			items: $items,
		}
	}

	## Configure grouped, stacked and normalized bars for display and export.
	BarSceneProps := {
		title : Str,
		description : Str ?? "",
		width : F32 ?? 640,
		height : F32 ?? 280,
		categories : List(Str),
		category_keys : List(Str) ?? [],
		series : List(BarSeries),
		orientation : BarOrientation ?? VerticalBars,
		layout : BarLayout ?? GroupedBars,
		visibility : ChartCore.SeriesVisibility ?? ChartCore.SeriesVisibility.all_visible,
		revision : U64 ?? 0,
	}.{
		is_eq : _
	}

	## Identity, domain and data validation failures from bar_plan.
	BarError : PlotFrame.Error

	## Use the live bar layout to produce a selectable plan and a keyed table.
	## Each cell preserves the original value, even with NormalizedBars.
	bar_plan : BarSceneProps -> Try(Viz.Plan, BarError)
	bar_plan = |props| {
		keys = if (props.category_keys.is_empty()) props.categories else props.category_keys
		if !(props.width.is_finite() and props.height.is_finite() and props.width > 104 and props.height > 52) {
			return Err(InvalidSize)
		}
		frame = bar_frame(props.width, props.height, props.orientation, Bool.False, Bool.False)
		plot = frame.plot
		computed = compute_bar_chart(props.categories, keys, props.series, props.visibility, frame, props.orientation, props.layout)?
		visible = props.series.keep_if(|s| props.visibility.is_visible(s.key))
		var $rows = []
		if !visible.is_empty() {
			for i in 0.U64..<keys.len() {
				key = keys.get(i) ?? crash "validated category"
				cells = visible.map(|s| (s.values.get(i) ?? crash "validated series length").to_str())
				$rows = $rows.append(Viz.Row.{ key, label: props.categories.get(i) ?? "", cells })
			}
		}
		var $marks = []
		for tick in computed.x_ticks {
			if props.orientation == HorizontalBars {
				$marks = $marks.append(Viz.Mark.{ shape: Line([{ x: tick.position, y: plot.y }, { x: tick.position, y: plot.y + plot.h }]), token: if (tick.value == 0) "@viz.axis" else "@viz.gridline", stroke: 1 })
			}
			$marks = $marks.append(Viz.Mark.{ shape: Text({ x: tick.position, y: plot.y + plot.h + 14, text: tick.label, size: 11 }), token: "@viz.label" })
		}
		for tick in computed.y_ticks {
			if props.orientation == VerticalBars {
				$marks = $marks.append(Viz.Mark.{ shape: Line([{ x: plot.x, y: tick.position }, { x: plot.x + plot.w, y: tick.position }]), token: if (tick.value == 0) "@viz.axis" else "@viz.gridline", stroke: 1 })
			}
			$marks = $marks.append(Viz.Mark.{ shape: Text({ x: plot.x - 8, y: tick.position, text: tick.label, size: 11, anchor: Right }), token: "@viz.label" })
		}
		var $i = 0.U64
		for row in $rows {
			for s in visible {
				x = computed.x.get($i) ?? crash "validated x"
				y = computed.y.get($i) ?? crash "validated y"
				w = computed.w.get($i) ?? crash "validated width"
				h = computed.h.get($i) ?? crash "validated height"
				token = match computed.fills.get($i) {
					Ok(Token(name)) => name
					_ => "@viz.1"
				}
				$marks = $marks.append(Viz.Mark.{ key: row.key, series: s.key, part: "bar", label: computed.a11y_labels.get($i) ?? row.label, token, shape: Box({ x, y, w, h }) })
				$i = $i + 1
			}
		}
		Ok(Viz.Plan.{ title: props.title, description: props.description, width: props.width, height: props.height, revision: props.revision, rows: $rows, columns: visible.map(|s| s.label), marks: $marks })
	}

	## A clipped signal-free scene. Use bar_plan to report invalid input before saving.
	bar_scene : BarSceneProps -> ChartCore.VectorScene
	bar_scene = |props| {
		plan = match Charts.bar_plan(props) {
			Ok(p) => p
			Err(problem) => return ChartCore.VectorScene.{ title: props.title, description: Str.inspect(problem), width: 640, height: 280, items: [] }
		}
		plot = bar_frame(props.width, props.height, props.orientation, Bool.False, Bool.False).plot
		vector = Viz.scene(plan, FluentTokens.default_light.data_viz)
		var $data = []
		var $labels = []
		for item in vector.items {
			match item {
				VText(_) => {
					$labels = $labels.append(item)
				}
				VRect(rect) => {
					$data = $data.append(VRect({ ..rect, radius: 3 }))
				}
				_ => {
					$data = $data.append(item)
				}
			}
		}
		{ ..vector, items: [VClipGroup({ clip: plot, children: $data })].concat($labels) }
	}
}

# ---------------------------------------------------------------------------
# Internal helpers & chart geometry computations

lift_data_table_props : Canvas.DataTableProps(ctx) -> Canvas.DataTableProps(Signals.In(ctx, Bool))
lift_data_table_props = |props| Canvas.DataTableProps.{
	label: props.label.lift(),
	columns: props.columns.map(
		|col| Canvas.TableColumn.{
			key: col.key,
			heading: col.heading,
			values: col.values.lift(),
			tones: match col.tones {
				DefaultTones => DefaultTones
				Tones(sig) => Tones(sig.lift())
			},
			presentations: match col.presentations {
				DefaultPresentations => DefaultPresentations
				Presentations(sig) => Presentations(sig.lift())
			},
			width: col.width,
			align: col.align,
			numerals: col.numerals,
		},
	),
	ids: match props.ids {
		DefaultIds => DefaultIds
		Ids(sig) => Ids(sig.lift())
	},
	selection_mode: props.selection_mode,
	selected: props.selected.lift(),
	on_select: props.on_select.lift(),
	selected_ids: props.selected_ids.lift(),
	on_select_ids: match props.on_select_ids {
		Ignore => Ignore
		Handle(h) => Handle(h.lift())
	},
	on_activate: match props.on_activate {
		Ignore => Ignore
		Handle(h) => Handle(h.lift())
	},
	on_row_hover: match props.on_row_hover {
		Ignore => Ignore
		Handle(h) => Handle(h.lift())
	},
	search: props.search.lift(),
	sort: props.sort.lift(),
	on_column_press: match props.on_column_press {
		Ignore => Ignore
		Handle(h) => Handle(h.lift())
	},
	pinned_footer_ids: props.pinned_footer_ids.lift(),
	visible_rows: props.visible_rows,
	height: props.height,
	density: props.density,
	label_visibility: props.label_visibility,
}

width_dip_hint : Look.Width, F32 -> F32
width_dip_hint = |w, fallback| match w {
	Fixed(px) => px.max(24).to_f32()
	Fill => fallback
}

build_sparkline_view :
	Signal(ctx, F32), [NoHandler, Handle(HandlerOf(ctx, Canvas.Size))], Signal(ctx, List(F64)), FluentLayout.GraphicDescription(ctx), Look.Width, U32, Str, Bool, Bool, ChartCore.CurveKind, [NoRef, Ref(F64)] -> Elem(ctx)
build_sparkline_view = |w_sig, on_size, values, description, width, height, color_token, area_fill, show_last_dot, curve, reference_value| {
	h_dip = height.max(12).to_f32()
	pad = 3.0.F32
	computed = values.map2(w_sig, |vals, w_dip| compute_sparkline(vals, w_dip, h_dip, pad, curve, reference_value))
	var $layers = []
	if area_fill {
		grad = Linear({
			angle_deg: 90.0,
			stops: [
				Canvas.token_stop("${color_token}*0.28", 0.0),
				Canvas.token_stop("${color_token}*0.0", 1.0),
			],
		})
		$layers = $layers.append(
			Primitive.LayerProps.{
				key: "spark-area",
				kind: Shapes(computed.map(|c| c.area_geom)),
				fill_gradient: FillGradient(Signals.const(Gradient(grad))),
			},
		)
	}
	match reference_value {
		NoRef => {}
		Ref(_) => {
			$layers = $layers.append(
				Primitive.LayerProps.{
					key: "spark-ref",
					kind: Lines({
						x: computed.map(|c| c.ref_x),
						y: computed.map(|c| c.ref_y),
						runs: computed.map(|c| c.ref_runs),
					}),
					stroke: Same(Signals.const(Token("@viz.axis"))),
					stroke_width: Same(Signals.const(1.0)),
					dash: [3.0, 2.0],
				},
			)
		}
	}
	$layers = $layers.append(
		Primitive.LayerProps.{
			key: "spark-line",
			kind: Shapes(computed.map(|c| c.line_geom)),
			stroke: Same(Signals.const(Token(color_token))),
			stroke_width: Same(Signals.const(1.5)),
			cap: Round,
			join: Round,
		},
	)
	if show_last_dot {
		$layers = $layers.append(
			Primitive.LayerProps.{
				key: "spark-last",
				kind: Symbols({
					symbol: Signals.const(InlineGeometry(Geometry.unit_circle)),
					x: computed.map(|c| c.last_x),
					y: computed.map(|c| c.last_y),
					size: Same(Signals.const(4.0)),
					size_space: Screen,
				}),
				fill: Same(Signals.const(Token(color_token))),
			},
		)
	}
	Canvas.view(
		{
			description,
			width,
			height: Fixed(height),
			world: w_sig.map(|w_dip| Canvas.world_rect(0.0, 0.0, w_dip, h_dip)),
			fit: Fill,
			on_size,
		},
		$layers,
	)
}

height_dip_hint : Look.SizeSpec, F32 -> F32
height_dip_hint = |h, fallback| match h {
	Fixed(px) => px.max(24).to_f32()
	Natural => fallback
	Fill => fallback
}

needs_responsive_size : Look.Width, Look.SizeSpec -> Bool
needs_responsive_size = |w, h| w == Fill or h == Fill

initial_chart_size : Canvas.Size
initial_chart_size = { width: 0.U32, height: 0.U32 }

update_chart_size : Canvas.Size, Canvas.Size -> Canvas.Size
update_chart_size = |cur, next|
	if next.width == 0 and next.height == 0 {
		cur
	} else {
		next
	}

resolve_chart_dims : Look.Width, Look.SizeSpec, F32, F32, Canvas.Size -> { width : F32, height : F32 }
resolve_chart_dims = |width_spec, height_spec, default_w, default_h, measured| {
	w_dip = match width_spec {
		Fixed(px) => px.max(24).to_f32()
		Fill => if (measured.width > 0) measured.width.max(24).to_f32() else default_w
	}
	h_dip = match height_spec {
		Fixed(px) => px.max(24).to_f32()
		Natural => if (measured.height > 0) measured.height.max(24).to_f32() else default_h
		Fill => if (measured.height > 0) measured.height.max(24).to_f32() else default_h
	}
	{ width: w_dip, height: h_dip }
}

bar_picks : List(Str), List(Str), List(Charts.BarSeries), ChartCore.SeriesVisibility -> List(Viz.Pick)
bar_picks = |labels, keys, series, visibility| {
	visible = series.keep_if(|s| visibility.is_visible(s.key))
	var $out = []
	for i in 0.U64..<labels.len() {
		key = (if (keys.is_empty()) labels else keys).get(i) ?? ""
		for s in visible {
			$out = $out.append(Part({ key, series: s.key, part: "bar" }))
		}
	}
	$out
}

scatter_picks : List(Charts.ScatterSeries), ChartCore.SeriesVisibility -> List(Viz.Pick)
scatter_picks = |series, visibility| {
	var $out = []
	for s in series {
		if visibility.is_visible(s.key) {
			var $index = 0.U64
			for p in s.points {
				if p.x.is_finite() and p.y.is_finite() {
					pick = if s.point_keys.is_empty() {
						Entity(s.key)
					} else {
						Part({ key: s.point_keys.get($index) ?? "", series: s.key, part: "point" })
					}
					$out = $out.append(pick)
				}
				$index = $index + 1
			}
		}
	}
	$out
}

ExtraLayerSpec(ctx) : { slot : [BelowData, AboveData, ScreenOverlay], spec : Primitive.LayerSpec(ctx) }

compile_extra_layer : Charts.ExtraLayer(ctx) -> ExtraLayerSpec(ctx)
compile_extra_layer = |e| { slot: e.slot, spec: Primitive.layer_spec(e.layer) }

lift_extra_layer : ExtraLayerSpec(ctx) -> ExtraLayerSpec(Signals.In(ctx, s))
lift_extra_layer = |e| { slot: e.slot, spec: Primitive.lift_layer(e.spec) }

lift_description : FluentLayout.GraphicDescription(ctx) -> FluentLayout.GraphicDescription(Signals.In(ctx, s))
lift_description = |desc| match desc {
	Decorative => Decorative
	Described(d) => Described({ label: d.label.lift(), details: d.details.lift() })
}

lift_center_kpi : Charts.CenterKpi(ctx) -> Charts.CenterKpi(Signals.In(ctx, s))
lift_center_kpi = |kpi| match kpi {
	NoCenter => NoCenter
	CenterKpi({ value, caption }) => CenterKpi({ value: value.lift(), caption: caption.lift() })
}

lift_behavior : Charts.ChartBehavior(ctx) -> Charts.ChartBehavior(Signals.In(ctx, s))
lift_behavior = |b| {
	tooltip: b.tooltip,
	zoom: b.zoom,
	brush: b.brush,
	viewport: match b.viewport {
		UncontrolledViewport => UncontrolledViewport
		ControlledViewport({ value, on_change }) => ControlledViewport({ value: value.lift(), on_change: on_change.lift() })
	},
	crosshair: match b.crosshair {
		LocalCrosshair => LocalCrosshair
		SharedCrosshair({ value, on_change }) => SharedCrosshair({ value: value.lift(), on_change: on_change.lift() })
	},
	on_brush: match b.on_brush {
		NoHandler => NoHandler
		Handle(h) => Handle(h.lift())
	},
	revision: b.revision.lift(),
	on_select_mark: match b.on_select_mark {
		NoHandler => NoHandler
		Handle(h) => Handle(h.lift())
	},
	locale: b.locale.lift(),
	a11y_threshold: b.a11y_threshold,
	reference: b.reference,
	test_id: b.test_id,
}

fallback_scale : () -> ChartCore.Scale
fallback_scale = || ChartCore.Scale.build(LinearScale({ min: 0.0, max: 1.0 }), (0.0, 100.0)) ?? crash "invariant: fallback scale"

mount_chart_canvas : ChartCore.PlotFrame, Look.Width, Look.SizeSpec, FluentLayout.GraphicDescription(ctx), Charts.ChartBehavior(ctx), List(Canvas.Layer(ctx)), List(Canvas.Layer(ctx)), List(Charts.ExtraLayer(ctx)), Signal(ctx, List(ChartPicks.Layer)) -> Elem(ctx)
mount_chart_canvas = |frame, width, height, description, behavior, data_layers, screen_layers, extra_layers, picks|
	mount_chart_canvas_s(
		Signals.const(frame),
		NoHandler,
		width,
		height,
		description,
		behavior,
		data_layers,
		screen_layers,
		extra_layers.map(compile_extra_layer),
		|| picks,
	)

mount_chart_canvas_s : Signal(ctx, ChartCore.PlotFrame), [NoHandler, Handle(HandlerOf(ctx, Canvas.Size))], Look.Width, Look.SizeSpec, FluentLayout.GraphicDescription(ctx), Charts.ChartBehavior(ctx), List(Canvas.Layer(ctx)), List(Canvas.Layer(ctx)), List(ExtraLayerSpec(ctx)), (() -> Signal(ctx, List(ChartPicks.Layer))) -> Elem(ctx)
mount_chart_canvas_s = |frame_sig, on_size, width, height, description, behavior, data_layers, screen_layers, extra_specs, picks| {
	# Signal.map evaluates static inputs immediately. Skip both the semantic
	# projection and the ID index when no handler is installed.
	index = match behavior.on_select_mark {
		NoHandler => Signals.const(Dict.empty())
		Handle(_) => picks().map2(behavior.revision, ChartPicks.build)
	}
	installed = match behavior.on_select_mark {
		NoHandler => data_layers
		Handle(_) => data_layers.map(
			|layer| if layer.pick == NotPickable {
				layer
			} else {
				ids = index.map(|lookup| lookup.get(layer.key).map_ok(|entry| entry.ids) ?? [])
				{ ..layer, ids: Ids(ids) }
			},
		)
	}
	below = extra_specs.keep_if(|e| e.slot == BelowData).map(|e| e.spec)
	above = extra_specs.keep_if(|e| e.slot == AboveData).map(|e| e.spec)
	overlay = extra_specs.keep_if(|e| e.slot == ScreenOverlay).map(|e| e.spec)
	crosshair_specs = match behavior.crosshair {
		LocalCrosshair => []
		SharedCrosshair({ value, .. }) => ChartCore.crosshair_layers_s(frame_sig, value, Signals.const([])).map(Primitive.layer_spec)
	}
	all_specs =
		below
			.concat(installed.map(Primitive.layer_spec))
			.concat(above)
			.concat(screen_layers.map(Primitive.layer_spec))
			.concat(crosshair_specs)
			.concat(overlay)
	is_interactive =
		behavior.zoom != NoZoom
			or behavior.brush != NoBrush
			or behavior.tooltip != NoTooltip
			or (
				match behavior.on_select_mark {
					NoHandler => Bool.False
					Handle(_) => Bool.True
				}
			)
			or (
				match behavior.on_brush {
					NoHandler => Bool.False
					Handle(_) => Bool.True
				}
			)
	interaction : Canvas.Interaction(ctx)
	interaction =
		if !is_interactive {
			ReadOnly
		} else {
			(zoom_cfg, zoom_axis, pan_cfg, pan_axis) = match behavior.zoom {
				NoZoom => (NoZoom, Both, NoPan, Both)
				ZoomX(b) => (Zoom({ min: b.min, max: b.max }), X, Pan(ClampToWorld), X)
				ZoomXY(b) => (Zoom({ min: b.min, max: b.max }), Both, Pan(ClampToWorld), Both)
			}
			(drag_mode, shift_brush) = match behavior.brush {
				NoBrush => (DragPan, NoShiftBrush)
				BrushX => (DragBrush(BrushX), NoShiftBrush)
				BrushXY => (DragBrush(BrushXY), NoShiftBrush)
				ShiftBrushX => (DragPan, ShiftBrush(BrushX))
				ShiftBrushXY => (DragPan, ShiftBrush(BrushXY))
			}
			(vp_sig, on_vp) = match behavior.viewport {
				UncontrolledViewport => (Signals.const(Canvas.viewport_rest), NoHandler)
				ControlledViewport({ value, on_change }) => (
					value,
					Handle(
						on_change.from_payload_by(
							value,
							|cur, res| match res {
								Ok(change) => change.viewport
								Err(_) => cur
							},
						),
					),
				)
			}
			on_brush_handler = match behavior.on_brush {
				NoHandler => NoHandler
				Handle(h) =>
					Handle(
						h.from_payload_by(
							Signals.const({}),
							|_, res| match res {
								Ok(ev) => ChartCore.BrushRange.{
									axis: ev.axis,
									x0: ev.world.x.to_f64(),
									x1: (ev.world.x + ev.world.w).to_f64(),
									y0: ev.world.y.to_f64(),
									y1: (ev.world.y + ev.world.h).to_f64(),
								}
								Err(_) => ChartCore.BrushRange.{ axis: BrushX, x0: 0.0, x1: 0.0, y0: 0.0, y1: 0.0 }
							},
						),
					)
			}
			on_mark_handler = match behavior.on_select_mark {
				NoHandler => NoHandler
				Handle(h) => Activate(h.from_payload_by(index, ChartPicks.resolve))
			}
			Interactive({
				viewport: vp_sig,
				on_viewport: on_vp,
				zoom: zoom_cfg,
				zoom_axis,
				pan: pan_cfg,
				pan_axis,
				drag: drag_mode,
				shift_brush,
				on_brush: on_brush_handler,
				on_mark: on_mark_handler,
			})
		}
	canvas_elem = Canvas.view_specs(
		{
			description,
			width,
			height,
			world: frame_sig.map(|f| Canvas.world_rect(0.0, 0.0, f.width, f.height)),
			fit: Fill,
			interaction,
			brush_bounds: BrushBounds(frame_sig.map(ChartCore.PlotFrame.clip)),
			reference: behavior.reference,
			a11y_threshold: behavior.a11y_threshold,
			test_id: behavior.test_id,
			on_size,
		},
		all_specs,
	)
	match (behavior.tooltip, behavior.crosshair) {
		(CrosshairTooltip, SharedCrosshair({ value, .. })) => {
			open_sig = value.map(
				|st| match st {
					NoCrosshair => Bool.False
					ActiveCrosshair(_) => Bool.True
				},
			)
			anchor_sig = { f: frame_sig, st: value }.Signals.Signal.map(
				|{ f, st }| match ChartCore.crosshair_anchor(f, st) {
					NoAnchor => FluentOverlays.AnchorRect.{ x: f.plot.x, y: f.plot.y }
					Anchor(r) => r
				},
			)
			readout_sig = { st: value, loc: behavior.locale }.Signals.Signal.map(
				|{ st, loc }| match st {
					NoCrosshair => ""
					ActiveCrosshair(pt) =>
						"${Format.number(pt.snapped_x, { locale: loc })} · ${Format.number(pt.y_world, { locale: loc })}"
				},
			)
			tooltip_elem = FluentOverlays.hosted_anchored_tooltip(
				{
					open: open_sig,
					anchor: anchor_sig,
					placement: Top,
					gap_dip: 8,
				},
				SignalsUi.text_with(readout_sig, { style: Caption, numerals: Tabular }),
			)
			Primitive.static_box({ layout: { dir: Stack, w: Pct(100.0) } }, [canvas_elem, tooltip_elem])
		}
		_ => canvas_elem
	}
}

build_line_chart_view :
	Signal(ctx, ChartCore.PlotFrame), [NoHandler, Handle(HandlerOf(ctx, Canvas.Size))], Signal(ctx, List(Charts.LineSeries)), Signal(ctx, ChartCore.SeriesVisibility), FluentLayout.GraphicDescription(ctx), Look.Width, Look.SizeSpec, [NumericX, TimeX], [LinearY, LogY], Str, Str, ChartCore.CurveKind, Charts.DecimatePolicy, List(Charts.ReferenceLine), List(Charts.ReferenceBand), Charts.ChartBehavior(ctx), List(ExtraLayerSpec(ctx)) -> Elem(ctx)
build_line_chart_view = |frame_sig, on_size, series_sig, visibility, description, width, height, x_scale, y_scale, x_title, y_title, curve, decimate, reference_lines, reference_bands, behavior, extra_specs| {
	enabled = match behavior.on_select_mark {
		NoHandler => Bool.False
		Handle(_) => Bool.True
	}
	state = { list: series_sig, vis: visibility, frame: frame_sig }.Signals.Signal.map(
		|{ list, vis, frame }| compute_line_chart(list, vis, frame, x_scale, y_scale, curve, decimate, reference_lines, reference_bands, enabled),
	)
	x_axes = ChartCore.PlotFrame.axis_layers_s(
		frame_sig,
		{ placement: BottomAxis, title: x_title, show_gridlines: Bool.False },
		state.map(|s| s.x_ticks),
	)
	y_axes = ChartCore.PlotFrame.axis_layers_s(
		frame_sig,
		{ placement: LeftAxis, title: y_title, show_gridlines: Bool.True },
		state.map(|s| s.y_ticks),
	)
	clip_sig = frame_sig.map(ChartCore.PlotFrame.clip)
	var $data_layers = []
	if !reference_bands.is_empty() {
		$data_layers = $data_layers.append(
			Primitive.LayerProps.{
				key: "line-ref-bands",
				kind: Rects({
					x: state.map(|s| s.band_x),
					y: PerMark(state.map(|s| s.band_y)),
					w: PerMark(state.map(|s| s.band_w)),
					h: PerMark(state.map(|s| s.band_h)),
				}),
				fill: PerMark(state.map(|s| s.band_fills)),
				clip: Clip(clip_sig),
			},
		)
	}
	if !reference_lines.is_empty() {
		$data_layers = $data_layers.append(
			Primitive.LayerProps.{
				key: "line-ref-lines",
				kind: Lines({
					x: state.map(|s| s.ref_x),
					y: state.map(|s| s.ref_y),
					runs: state.map(|s| s.ref_runs),
				}),
				stroke: PerMark(state.map(|s| s.ref_strokes)),
				stroke_width: Same(Signals.const(1.0)),
				dash: [4.0, 3.0],
				clip: Clip(clip_sig),
			},
		)
	}
	$data_layers = $data_layers.append(
		Primitive.LayerProps.{
			key: "line-series",
			kind: Shapes(state.map(|s| s.lines_geom)),
			stroke: PerMark(state.map(|s| s.line_strokes)),
			stroke_width: Same(Signals.const(2.0)),
			cap: Round,
			join: Round,
			dash_palette: [[], [6.0, 3.0], [2.0, 2.0], [8.0, 3.0, 2.0, 3.0]],
			dash_index: PerMark(state.map(|s| s.dash_indices)),
			clip: Clip(clip_sig),
			pick: PickStroke,
			a11y: Labelled({
				name: "Line series",
				role_description: "series",
				labels: state.map(|s| s.series_labels),
			}),
		},
	)
	$data_layers = $data_layers.append(
		Primitive.LayerProps.{
			key: "line-markers",
			kind: Symbols({
				symbol: Signals.const(InlineGeometry(Geometry.unit_circle)),
				x: state.map(|s| s.dot_x),
				y: state.map(|s| s.dot_y),
				size: Same(Signals.const(5.5)),
				size_space: Screen,
			}),
			fill: PerMark(state.map(|s| s.dot_fills)),
			stroke: Same(Signals.const(Token("@card.default"))),
			stroke_width: Same(Signals.const(1.5)),
			clip: Clip(clip_sig),
			pick: PickBounds,
		},
	)
	mount_chart_canvas_s(frame_sig, on_size, width, height, description, behavior, $data_layers, x_axes.concat(y_axes), extra_specs, || state.map(|s| [{ layer: "line-series", picks: s.series_keys.map(|key| Entity(key)) }, { layer: "line-markers", picks: s.dot_picks }]))
}

build_area_chart_view :
	Signal(ctx, ChartCore.PlotFrame), [NoHandler, Handle(HandlerOf(ctx, Canvas.Size))], Signal(ctx, List(Charts.LineSeries)), Signal(ctx, ChartCore.SeriesVisibility), FluentLayout.GraphicDescription(ctx), Look.Width, Look.SizeSpec, [NumericX, TimeX], Charts.AreaStack, Bool, ChartCore.CurveKind, Str, Str, Charts.ChartBehavior(ctx), List(ExtraLayerSpec(ctx)) -> Elem(ctx)
build_area_chart_view = |frame_sig, on_size, series_sig, visibility, description, width, height, x_scale, stack, gradient_fill, curve, x_title, y_title, behavior, extra_specs| {
	state = { list: series_sig, vis: visibility, frame: frame_sig }.Signals.Signal.map(
		|{ list, vis, frame }| compute_area_chart(list, vis, frame, x_scale, stack, curve, gradient_fill),
	)
	x_axes = ChartCore.PlotFrame.axis_layers_s(
		frame_sig,
		{ placement: BottomAxis, title: x_title, show_gridlines: Bool.False },
		state.map(|s| s.x_ticks),
	)
	y_axes = ChartCore.PlotFrame.axis_layers_s(
		frame_sig,
		{ placement: LeftAxis, title: y_title, show_gridlines: Bool.True },
		state.map(|s| s.y_ticks),
	)
	clip_sig = frame_sig.map(ChartCore.PlotFrame.clip)
	data_layers = [
		Primitive.LayerProps.{
			key: "area-fills",
			kind: Shapes(state.map(|s| s.area_geom)),
			fill: PerMark(state.map(|s| s.area_fills)),
			clip: Clip(clip_sig),
			pick: PickFill,
			a11y: Labelled({
				name: "Area series",
				role_description: "series",
				labels: state.map(|s| s.series_labels),
			}),
		},
		Primitive.LayerProps.{
			key: "area-strokes",
			kind: Shapes(state.map(|s| s.line_geom)),
			stroke: PerMark(state.map(|s| s.line_strokes)),
			stroke_width: Same(Signals.const(2.0)),
			cap: Round,
			join: Round,
			clip: Clip(clip_sig),
		},
	]
	mount_chart_canvas_s(frame_sig, on_size, width, height, description, behavior, data_layers, x_axes.concat(y_axes), extra_specs, || state.map(|s| [{ layer: "area-fills", picks: s.keys.map(|key| Entity(key)) }]))
}

build_bar_chart_view :
	Signal(ctx, ChartCore.PlotFrame), [NoHandler, Handle(HandlerOf(ctx, Canvas.Size))], Signal(ctx, List(Str)), Signal(ctx, List(Str)), [NoHighlight, Highlight(Signal(ctx, Viz.Pick))], Signal(ctx, List(Charts.BarSeries)), Signal(ctx, ChartCore.SeriesVisibility), FluentLayout.GraphicDescription(ctx), Look.Width, Look.SizeSpec, Charts.BarOrientation, Charts.BarLayout, F32, Bool, Str, Str, Charts.ChartBehavior(ctx), List(ExtraLayerSpec(ctx)) -> Elem(ctx)
build_bar_chart_view = |frame_sig, on_size, categories, category_keys, highlight, series_sig, visibility, description, width, height, orientation, layout, corner_radius, show_value_labels, x_title, y_title, behavior, extra_specs| {
	state = { cats: categories, keys: category_keys, list: series_sig, vis: visibility, frame: frame_sig }.Signals.Signal.map(
		|{ cats, keys, list, vis, frame }| compute_bar_chart(cats, if (keys.is_empty()) cats else keys, list, vis, frame, orientation, layout) ?? empty_bar_chart,
	)
	x_axes = ChartCore.PlotFrame.axis_layers_s(
		frame_sig,
		{ placement: BottomAxis, title: x_title, show_gridlines: orientation == HorizontalBars },
		state.map(|s| s.x_ticks),
	)
	y_axes = ChartCore.PlotFrame.axis_layers_s(
		frame_sig,
		{ placement: LeftAxis, title: y_title, show_gridlines: orientation == VerticalBars },
		state.map(|s| s.y_ticks),
	)
	clip_sig = frame_sig.map(ChartCore.PlotFrame.clip)
	picks = match (highlight, behavior.on_select_mark) {
		(NoHighlight, NoHandler) => Signals.const([])
		_ => { has_data: state.map(|s| !s.x.is_empty()), categories, category_keys, list: series_sig, vis: visibility }.Signals.Signal.map(|v| if (v.has_data) bar_picks(v.categories, v.category_keys, v.list, v.vis) else [])
	}
	var $data_layers = [
		Primitive.LayerProps.{
			key: "bar-rects",
			stroke: match highlight {
				NoHighlight => Default
				Highlight(_) => Same(Signals.const(Token("@viz.title")))
			},
			stroke_width: match highlight {
				NoHighlight => Default
				Highlight(selected) => PerMark(
					picks.map2(
						selected,
						|items, pick| items.map(
							|item| {
								active = match pick {
									Entity(key) => Viz.key(item) == key
									Part(_) => item == pick
									_ => Bool.False
								}
								if (active) 3.0 else 0.0
							},
						),
					),
				)
			},
			kind: Rects({
				x: state.map(|s| s.x),
				y: PerMark(state.map(|s| s.y)),
				w: PerMark(state.map(|s| s.w)),
				h: PerMark(state.map(|s| s.h)),
			}),
			fill: PerMark(state.map(|s| s.fills)),
			rect_radius: corner_radius,
			hover: Hover(Signals.const(Primitive.HoverStyle.{ stroke: Token("@accent.default") })),
			clip: Clip(clip_sig),
			pick: PickFill,
			a11y: Labelled({
				name: "Bars",
				role_description: "bar",
				labels: state.map(|s| s.a11y_labels),
			}),
		},
	]
	if show_value_labels {
		$data_layers = $data_layers.append(
			Primitive.LayerProps.{
				key: "bar-values",
				kind: Labels({
					x: state.map(|s| s.lbl_x),
					y: state.map(|s| s.lbl_y),
					text: state.map(|s| s.lbl_text),
					font_size: Same(Signals.const(10.5)),
					numerals: Tabular,
					anchor: if (orientation == VerticalBars) Bottom else Left,
				}),
				fill: Same(Signals.const(Token("@viz.title"))),
				clip: Clip(clip_sig),
			},
		)
	}
	mount_chart_canvas_s(frame_sig, on_size, width, height, description, behavior, $data_layers, x_axes.concat(y_axes), extra_specs, || picks.map(|entries| [{ layer: "bar-rects", picks: entries }]))
}

build_histogram_view :
	Signal(ctx, ChartCore.PlotFrame), [NoHandler, Handle(HandlerOf(ctx, Canvas.Size))], Signal(ctx, List(F64)), FluentLayout.GraphicDescription(ctx), Look.Width, Look.SizeSpec, ChartCore.BinProps, Charts.HistogramMetric, Str, Bool, Str, Str, Charts.ChartBehavior(ctx), List(ExtraLayerSpec(ctx)) -> Elem(ctx)
build_histogram_view = |frame_sig, on_size, values_sig, description, width, height, binning, metric, color_token, show_mean_line, x_title, y_title, behavior, extra_specs| {
	state = { vals: values_sig, frame: frame_sig }.Signals.Signal.map(
		|{ vals, frame }| compute_histogram_chart(vals, binning, metric, frame),
	)
	x_axes = ChartCore.PlotFrame.axis_layers_s(
		frame_sig,
		{ placement: BottomAxis, title: x_title, show_gridlines: Bool.False },
		state.map(|s| s.x_ticks),
	)
	y_axes = ChartCore.PlotFrame.axis_layers_s(
		frame_sig,
		{ placement: LeftAxis, title: y_title, show_gridlines: Bool.True },
		state.map(|s| s.y_ticks),
	)
	clip_sig = frame_sig.map(ChartCore.PlotFrame.clip)
	var $data_layers = [
		Primitive.LayerProps.{
			key: "hist-bars",
			kind: Rects({
				x: state.map(|s| s.x),
				y: PerMark(state.map(|s| s.y)),
				w: PerMark(state.map(|s| s.w)),
				h: PerMark(state.map(|s| s.h)),
			}),
			fill: Same(Signals.const(Token(color_token))),
			rect_radius: 1.5,
			hover: Hover(Signals.const(Primitive.HoverStyle.{ stroke: Token("@accent.default") })),
			clip: Clip(clip_sig),
			pick: PickFill,
			a11y: Labelled({
				name: "Histogram bins",
				role_description: "bin",
				labels: state.map(|s| s.a11y_labels),
			}),
		},
	]
	if show_mean_line {
		$data_layers = $data_layers.append(
			Primitive.LayerProps.{
				key: "hist-mean",
				kind: Lines({
					x: state.map(|s| s.mean_x),
					y: state.map(|s| s.mean_y),
					runs: state.map(|s| s.mean_runs),
				}),
				stroke: Same(Signals.const(Token("@viz.6"))),
				stroke_width: Same(Signals.const(1.5)),
				dash: [5.0, 3.0],
				clip: Clip(clip_sig),
			},
		)
	}
	mount_chart_canvas_s(
		frame_sig,
		on_size,
		width,
		height,
		description,
		behavior,
		$data_layers,
		x_axes.concat(y_axes),
		extra_specs,
		|| state.map2(
			behavior.revision,
			|s, rev| [
				{
					layer: "hist-bars",
					picks: s.bins.map_with_index(
						|b, i| {
							close = if (i + 1 == s.bins.len()) "]" else ")"
							range = "[${b.x0.to_str()},${b.x1.to_str()}${close}"
							Group({ key: range, query: range, revision: rev })
						},
					),
				},
			],
		),
	)
}

build_donut_chart_view :
	Signal(ctx, ChartCore.PlotFrame), [NoHandler, Handle(HandlerOf(ctx, Canvas.Size))], Signal(ctx, List(Charts.PieSlice)), FluentLayout.GraphicDescription(ctx), Look.Width, Look.SizeSpec, F32, F32, F32, Charts.CenterKpi(ctx), Charts.ChartBehavior(ctx), List(ExtraLayerSpec(ctx)) -> Elem(ctx)
build_donut_chart_view = |frame_sig, on_size, slices_sig, description, width, height, inner_ratio, pad_angle, corner_radius, center_kpi, behavior, extra_specs| {
	state = { sl: slices_sig, frame: frame_sig }.Signals.Signal.map(
		|{ sl, frame }| {
			cx = frame.width * 0.5
			cy = frame.height * 0.5
			outer_r = (frame.width.min(frame.height) * 0.5 - 14.0).max(12.0)
			inner_r = outer_r * inner_ratio.max(0.0).min(0.9)
			compute_donut_chart(sl, cx, cy, inner_r, outer_r, pad_angle, corner_radius)
		},
	)
	data_layers = [
		Primitive.LayerProps.{
			key: "donut-slices",
			kind: Shapes(state.map(|s| s.geom)),
			fill: PerMark(state.map(|s| s.fills)),
			hover: Hover(Signals.const(Primitive.HoverStyle.{ stroke: Token("@accent.default") })),
			pick: PickFill,
			a11y: Labelled({
				name: "Slices",
				role_description: "slice",
				labels: state.map(|s| s.labels),
			}),
		},
	]
	screen_layers : List(Canvas.Layer(ctx))
	screen_layers = match center_kpi {
		NoCenter => []
		CenterKpi({ value, caption }) => [
			Primitive.LayerProps.{
				key: "donut-center-val",
				kind: Labels({
					x: frame_sig.map(|f| [f.width * 0.5]),
					y: frame_sig.map(|f| [f.height * 0.5 - 7.0]),
					text: value.map(|v| [v]),
					font_size: Same(Signals.const(20.0)),
					font_weight: 600,
					numerals: Tabular,
					anchor: Center,
					collide: NoCollide,
				}),
				fill: Same(Signals.const(Token("@viz.title"))),
				space: ScreenSpace,
			},
			Primitive.LayerProps.{
				key: "donut-center-cap",
				kind: Labels({
					x: frame_sig.map(|f| [f.width * 0.5]),
					y: frame_sig.map(|f| [f.height * 0.5 + 12.0]),
					text: caption.map(|c| [c]),
					font_size: Same(Signals.const(11.0)),
					anchor: Center,
					collide: NoCollide,
				}),
				fill: Same(Signals.const(Token("@viz.label"))),
				space: ScreenSpace,
			},
		]
	}
	mount_chart_canvas_s(frame_sig, on_size, width, height, description, behavior, data_layers, screen_layers, extra_specs, || state.map(|s| [{ layer: "donut-slices", picks: s.keys.map(|key| Entity(key)) }]))
}

build_heatmap_view :
	Signal(ctx, ChartCore.PlotFrame), [NoHandler, Handle(HandlerOf(ctx, Canvas.Size))], Signal(ctx, List(Str)), Signal(ctx, List(Str)), Signal(ctx, List(List(F64))), FluentLayout.GraphicDescription(ctx), Look.Width, Look.SizeSpec, Charts.HeatmapRamp, Bool, Charts.ChartBehavior(ctx), List(ExtraLayerSpec(ctx)) -> Elem(ctx)
build_heatmap_view = |frame_sig, on_size, x_labels, y_labels, cells, description, width, height, ramp, show_cell_values, behavior, extra_specs| {
	state = { xs: x_labels, ys: y_labels, grid: cells, frame: frame_sig }.Signals.Signal.map(
		|{ xs, ys, grid, frame }| compute_heatmap(xs, ys, grid, frame, ramp),
	)
	x_axes = ChartCore.PlotFrame.axis_layers_s(
		frame_sig,
		{ placement: BottomAxis, show_gridlines: Bool.False, show_domain_line: Bool.False, show_tick_marks: Bool.False },
		state.map(|s| s.x_ticks),
	)
	y_axes = ChartCore.PlotFrame.axis_layers_s(
		frame_sig,
		{ placement: LeftAxis, show_gridlines: Bool.False, show_domain_line: Bool.False, show_tick_marks: Bool.False },
		state.map(|s| s.y_ticks),
	)
	clip_sig = frame_sig.map(ChartCore.PlotFrame.clip)
	var $data_layers = [
		Primitive.LayerProps.{
			key: "heatmap-cells",
			kind: Rects({
				x: state.map(|s| s.x),
				y: PerMark(state.map(|s| s.y)),
				w: PerMark(state.map(|s| s.w)),
				h: PerMark(state.map(|s| s.h)),
			}),
			fill: PerMark(state.map(|s| s.fills)),
			rect_radius: 2.0,
			hover: Hover(Signals.const(Primitive.HoverStyle.{ stroke: Token("@accent.default") })),
			clip: Clip(clip_sig),
			pick: PickFill,
			a11y: Labelled({
				name: "Heatmap cells",
				role_description: "cell",
				labels: state.map(|s| s.a11y_labels),
			}),
		},
	]
	if show_cell_values {
		$data_layers = $data_layers.append(
			Primitive.LayerProps.{
				key: "heatmap-values",
				kind: Labels({
					x: state.map(|s| s.lbl_x),
					y: state.map(|s| s.lbl_y),
					text: state.map(|s| s.lbl_text),
					font_size: Same(Signals.const(10.5)),
					numerals: Tabular,
					anchor: Center,
					collide: NoCollide,
				}),
				fill: Same(Signals.const(Token("@viz.title"))),
				clip: Clip(clip_sig),
			},
		)
	}
	mount_chart_canvas_s(frame_sig, on_size, width, height, description, behavior, $data_layers, x_axes.concat(y_axes), extra_specs, || x_labels.map2(y_labels, |xs, ys| [{ layer: "heatmap-cells", picks: ys.fold([], |acc, y| acc.concat(xs.map(|x| Part({ key: y, series: x, part: "cell" })))) }]))
}

build_waterfall_view :
	Signal(ctx, ChartCore.PlotFrame), [NoHandler, Handle(HandlerOf(ctx, Canvas.Size))], Signal(ctx, List(Charts.WaterfallStep)), FluentLayout.GraphicDescription(ctx), Look.Width, Look.SizeSpec, Bool, Bool, Str, Charts.ChartBehavior(ctx), List(ExtraLayerSpec(ctx)) -> Elem(ctx)
build_waterfall_view = |frame_sig, on_size, steps_sig, description, width, height, show_connectors, show_value_labels, y_title, behavior, extra_specs| {
	state = { st: steps_sig, frame: frame_sig }.Signals.Signal.map(
		|{ st, frame }| compute_waterfall(st, frame),
	)
	x_axes = ChartCore.PlotFrame.axis_layers_s(
		frame_sig,
		{ placement: BottomAxis, show_gridlines: Bool.False },
		state.map(|s| s.x_ticks),
	)
	y_axes = ChartCore.PlotFrame.axis_layers_s(
		frame_sig,
		{ placement: LeftAxis, title: y_title, show_gridlines: Bool.True },
		state.map(|s| s.y_ticks),
	)
	clip_sig = frame_sig.map(ChartCore.PlotFrame.clip)
	var $data_layers = []
	if show_connectors {
		$data_layers = $data_layers.append(
			Primitive.LayerProps.{
				key: "waterfall-connectors",
				kind: Lines({
					x: state.map(|s| s.conn_x),
					y: state.map(|s| s.conn_y),
					runs: state.map(|s| s.conn_runs),
				}),
				stroke: Same(Signals.const(Token("@viz.axis"))),
				stroke_width: Same(Signals.const(1.0)),
				dash: [3.0, 2.0],
				clip: Clip(clip_sig),
			},
		)
	}
	$data_layers = $data_layers.append(
		Primitive.LayerProps.{
			key: "waterfall-bars",
			kind: Rects({
				x: state.map(|s| s.x),
				y: PerMark(state.map(|s| s.y)),
				w: PerMark(state.map(|s| s.w)),
				h: PerMark(state.map(|s| s.h)),
			}),
			fill: PerMark(state.map(|s| s.fills)),
			rect_radius: 2.5,
			hover: Hover(Signals.const(Primitive.HoverStyle.{ stroke: Token("@accent.default") })),
			clip: Clip(clip_sig),
			pick: PickFill,
			a11y: Labelled({
				name: "Waterfall steps",
				role_description: "step",
				labels: state.map(|s| s.a11y_labels),
			}),
		},
	)
	if show_value_labels {
		$data_layers = $data_layers.append(
			Primitive.LayerProps.{
				key: "waterfall-values",
				kind: Labels({
					x: state.map(|s| s.lbl_x),
					y: state.map(|s| s.lbl_y),
					text: state.map(|s| s.lbl_text),
					font_size: Same(Signals.const(10.5)),
					numerals: Tabular,
					anchor: Bottom,
				}),
				fill: Same(Signals.const(Token("@viz.title"))),
				clip: Clip(clip_sig),
			},
		)
	}
	mount_chart_canvas_s(frame_sig, on_size, width, height, description, behavior, $data_layers, x_axes.concat(y_axes), extra_specs, || steps_sig.map(|steps| [{ layer: "waterfall-bars", picks: steps.map(|step| Entity(if (step.key.is_empty()) step.label else step.key)) }]))
}

build_box_plot_view :
	Signal(ctx, ChartCore.PlotFrame), [NoHandler, Handle(HandlerOf(ctx, Canvas.Size))], Signal(ctx, List(Charts.BoxGroup)), FluentLayout.GraphicDescription(ctx), Look.Width, Look.SizeSpec, Bool, Str, Charts.ChartBehavior(ctx), List(ExtraLayerSpec(ctx)) -> Elem(ctx)
build_box_plot_view = |frame_sig, on_size, groups_sig, description, width, height, show_outliers, y_title, behavior, extra_specs| {
	state = { gs: groups_sig, frame: frame_sig }.Signals.Signal.map(
		|{ gs, frame }| compute_box_plot(gs, frame),
	)
	x_axes = ChartCore.PlotFrame.axis_layers_s(
		frame_sig,
		{ placement: BottomAxis, show_gridlines: Bool.False },
		state.map(|s| s.x_ticks),
	)
	y_axes = ChartCore.PlotFrame.axis_layers_s(
		frame_sig,
		{ placement: LeftAxis, title: y_title, show_gridlines: Bool.True },
		state.map(|s| s.y_ticks),
	)
	clip_sig = frame_sig.map(ChartCore.PlotFrame.clip)
	var $data_layers = [
		Primitive.LayerProps.{
			key: "box-whiskers",
			kind: Lines({
				x: state.map(|s| s.whisk_x),
				y: state.map(|s| s.whisk_y),
				runs: state.map(|s| s.whisk_runs),
			}),
			stroke: Same(Signals.const(Token("@viz.axis"))),
			stroke_width: Same(Signals.const(1.5)),
			clip: Clip(clip_sig),
		},
		Primitive.LayerProps.{
			key: "box-iqr",
			kind: Rects({
				x: state.map(|s| s.box_x),
				y: PerMark(state.map(|s| s.box_y)),
				w: PerMark(state.map(|s| s.box_w)),
				h: PerMark(state.map(|s| s.box_h)),
			}),
			fill: PerMark(state.map(|s| s.box_fills)),
			stroke: PerMark(state.map(|s| s.box_strokes)),
			stroke_width: Same(Signals.const(1.5)),
			rect_radius: 2.0,
			clip: Clip(clip_sig),
			pick: PickFill,
			a11y: Labelled({
				name: "Box groups",
				role_description: "box",
				labels: state.map(|s| s.a11y_labels),
			}),
		},
		Primitive.LayerProps.{
			key: "box-medians",
			kind: Lines({
				x: state.map(|s| s.med_x),
				y: state.map(|s| s.med_y),
				runs: state.map(|s| s.med_runs),
			}),
			stroke: Same(Signals.const(Token("@viz.title"))),
			stroke_width: Same(Signals.const(2.0)),
			clip: Clip(clip_sig),
		},
	]
	if show_outliers {
		$data_layers = $data_layers.append(
			Primitive.LayerProps.{
				key: "box-outliers",
				kind: Symbols({
					symbol: Signals.const(InlineGeometry(Geometry.unit_circle)),
					x: state.map(|s| s.out_x),
					y: state.map(|s| s.out_y),
					size: Same(Signals.const(5.0)),
					size_space: Screen,
				}),
				fill: Same(Signals.const(Token("@viz.6"))),
				clip: Clip(clip_sig),
			},
		)
	}
	mount_chart_canvas_s(frame_sig, on_size, width, height, description, behavior, $data_layers, x_axes.concat(y_axes), extra_specs, || state.map(|s| [{ layer: "box-iqr", picks: s.keys.map(|key| Entity(key)) }]))
}

build_gantt_view :
	Signal(ctx, ChartCore.PlotFrame), [NoHandler, Handle(HandlerOf(ctx, Canvas.Size))], Signal(ctx, List(Charts.GanttTask)), List(Charts.GanttDependency), FluentLayout.GraphicDescription(ctx), Look.Width, Look.SizeSpec, Charts.ChartBehavior(ctx), List(ExtraLayerSpec(ctx)) -> Elem(ctx)
build_gantt_view = |frame_sig, on_size, tasks_sig, dependencies, description, width, height, behavior, extra_specs| {
	state = { ts: tasks_sig, frame: frame_sig }.Signals.Signal.map(
		|{ ts, frame }| compute_gantt(ts, dependencies, frame),
	)
	x_axes = ChartCore.PlotFrame.axis_layers_s(
		frame_sig,
		{ placement: BottomAxis, show_gridlines: Bool.True },
		state.map(|s| s.x_ticks),
	)
	y_axes = ChartCore.PlotFrame.axis_layers_s(
		frame_sig,
		{ placement: LeftAxis, show_gridlines: Bool.False },
		state.map(|s| s.y_ticks),
	)
	clip_sig = frame_sig.map(ChartCore.PlotFrame.clip)
	data_layers = [
		Primitive.LayerProps.{
			key: "gantt-deps",
			kind: Lines({
				x: state.map(|s| s.dep_x),
				y: state.map(|s| s.dep_y),
				runs: state.map(|s| s.dep_runs),
			}),
			stroke: Same(Signals.const(Token("@viz.axis"))),
			stroke_width: Same(Signals.const(1.2)),
			clip: Clip(clip_sig),
		},
		Primitive.LayerProps.{
			key: "gantt-arrows",
			kind: Shapes(state.map(|s| s.arrow_geom)),
			fill: Same(Signals.const(Token("@viz.axis"))),
			clip: Clip(clip_sig),
		},
		Primitive.LayerProps.{
			key: "gantt-tasks",
			kind: Rects({
				x: state.map(|s| s.task_x),
				y: PerMark(state.map(|s| s.task_y)),
				w: PerMark(state.map(|s| s.task_w)),
				h: PerMark(state.map(|s| s.task_h)),
			}),
			fill: PerMark(state.map(|s| s.task_fills)),
			rect_radius: 4.0,
			hover: Hover(Signals.const(Primitive.HoverStyle.{ stroke: Token("@accent.default") })),
			clip: Clip(clip_sig),
			pick: PickFill,
			a11y: Labelled({
				name: "Tasks",
				role_description: "task",
				labels: state.map(|s| s.a11y_labels),
			}),
		},
		Primitive.LayerProps.{
			key: "gantt-progress",
			kind: Rects({
				x: state.map(|s| s.prog_x),
				y: PerMark(state.map(|s| s.prog_y)),
				w: PerMark(state.map(|s| s.prog_w)),
				h: PerMark(state.map(|s| s.prog_h)),
			}),
			fill: PerMark(state.map(|s| s.prog_fills)),
			rect_radius: 4.0,
			clip: Clip(clip_sig),
		},
		Primitive.LayerProps.{
			key: "gantt-milestones",
			pick: PickBounds,
			kind: Symbols({
				symbol: Signals.const(InlineGeometry(ChartCore.marker_geometry(DiamondMarker))),
				x: state.map(|s| s.mile_x),
				y: state.map(|s| s.mile_y),
				size: Same(Signals.const(12.0)),
				size_space: Screen,
			}),
			fill: Same(Signals.const(Token("@viz.6"))),
			clip: Clip(clip_sig),
		},
	]
	mount_chart_canvas_s(frame_sig, on_size, width, height, description, behavior, data_layers, x_axes.concat(y_axes), extra_specs, || tasks_sig.map(|tasks| [{ layer: "gantt-tasks", picks: tasks.keep_if(|task| !task.milestone).map(|task| Entity(task.id.to_str())) }, { layer: "gantt-milestones", picks: tasks.keep_if(|task| task.milestone).map(|task| Entity(task.id.to_str())) }]))
}

# --- Sparkline / Micro-chart computations ---

SparklineComputed : {
	line_geom : Canvas.GeometrySource,
	area_geom : Canvas.GeometrySource,
	last_x : List(F32),
	last_y : List(F32),
	ref_x : List(F32),
	ref_y : List(F32),
	ref_runs : List(U32),
}

compute_sparkline : List(F64), F32, F32, F32, ChartCore.CurveKind, [NoRef, Ref(F64)] -> SparklineComputed
compute_sparkline = |raw, w_dip, h_dip, pad, curve, ref_val| {
	finite = raw.keep_if(|v| v.is_finite())
	n = finite.len()
	if n == 0 {
		return { line_geom: NoGeometry, area_geom: NoGeometry, last_x: [], last_y: [], ref_x: [], ref_y: [], ref_runs: [] }
	}
	first_v = finite.get(0) ?? 0.0
	var $vmin = first_v
	var $vmax = first_v
	for v in finite {
		$vmin = $vmin.min(v)
		$vmax = $vmax.max(v)
	}
	match ref_val {
		NoRef => {}
		Ref(rv) if rv.is_finite() => {
			$vmin = $vmin.min(rv)
			$vmax = $vmax.max(rv)
		}
		_ => {}
	}
	span = if (($vmax - $vmin).abs() <= 1.0e-12) 1.0 else $vmax - $vmin
	inner_w = (w_dip - 2.0 * pad).max(1.0)
	inner_h = (h_dip - 2.0 * pad).max(1.0)
	bottom_y = h_dip - pad
	map_y = |v| (bottom_y.to_f64() - ((v - $vmin) / span) * inner_h.to_f64()).to_f32_wrap()
	var $pts = List.with_capacity(n)
	var $area_samples = List.with_capacity(n)
	var $i = 0.U64
	while $i < n {
		v = finite.get($i) ?? first_v
		px = if (n == 1) w_dip * 0.5 else pad + ($i.to_f32() / (n - 1).to_f32()) * inner_w
		py = map_y(v)
		$pts = $pts.append({ x: px, y: py })
		$area_samples = $area_samples.append({ x: px, y0: bottom_y, y1: py })
		$i = $i + 1
	}
	line_els = curve_to_path_local($pts, curve)
	line_geom =
		if line_els.len() >= 2 {
			match Geometry.build([{ id: 0, path: line_els }]) {
				Ok(g) => InlineGeometry(g)
				Err(_) => NoGeometry
			}
		} else {
			NoGeometry
		}
	area_els = ChartCore.area_polygon($area_samples, curve)
	area_geom =
		if !area_els.is_empty() {
			match Geometry.build([{ id: 0, path: area_els }]) {
				Ok(g) => InlineGeometry(g)
				Err(_) => NoGeometry
			}
		} else {
			NoGeometry
		}
	last_pt = $pts.last() ?? { x: w_dip * 0.5, y: h_dip * 0.5 }
	(ref_x, ref_y, ref_runs) = match ref_val {
		Ref(rv) if rv.is_finite() => {
			ry = map_y(rv)
			([pad, w_dip - pad], [ry, ry], [2.U32])
		}
		_ => ([], [], [])
	}
	{ line_geom, area_geom, last_x: [last_pt.x], last_y: [last_pt.y], ref_x, ref_y, ref_runs }
}

RectMarkColumns : {
	x : List(F32),
	y : List(F32),
	w : List(F32),
	h : List(F32),
	fills : List(Canvas.MarkColor),
}

compute_spark_bars : List(F64), F32, F32, F32, Str, Bool -> RectMarkColumns
compute_spark_bars = |raw, w_dip, h_dip, gap, color_token, highlight_max| {
	finite = raw.keep_if(|v| v.is_finite())
	n = finite.len()
	if n == 0 {
		return { x: [], y: [], w: [], h: [], fills: [] }
	}
	var $vmax = 0.0
	var $max_i = 0.U64
	var $i = 0.U64
	for v in finite {
		if v > $vmax {
			$vmax = v
			$max_i = $i
		}
		$i = $i + 1
	}
	scale_max = if ($vmax <= 1.0e-12) 1.0 else $vmax
	total_gap = gap * (if (n > 1) (n - 1).to_f32() else 0.0)
	bar_w = ((w_dip - total_gap) / n.to_f32()).max(1.0)
	var $xs = List.with_capacity(n)
	var $ys = List.with_capacity(n)
	var $ws = List.with_capacity(n)
	var $hs = List.with_capacity(n)
	var $fills = List.with_capacity(n)
	var $idx = 0.U64
	for v in finite {
		bh = ((v.max(0.0) / scale_max) * (h_dip - 2.0).to_f64()).to_f32_wrap().max(1.0)
		bx = $idx.to_f32() * (bar_w + gap)
		by = h_dip - bh
		tok = if (highlight_max and $idx == $max_i) "@accent.default" else color_token
		$xs = $xs.append(bx)
		$ys = $ys.append(by)
		$ws = $ws.append(bar_w)
		$hs = $hs.append(bh)
		$fills = $fills.append(Token(tok))
		$idx = $idx + 1
	}
	{ x: $xs, y: $ys, w: $ws, h: $hs, fills: $fills }
}

BulletComputed : {
	range_x : List(F32),
	range_w : List(F32),
	range_fills : List(Canvas.MarkColor),
	val_w : F32,
	tgt_x : F32,
}

compute_bullet : F64, F64, List(F64), F32, F32, Str -> BulletComputed
compute_bullet = |val, tgt, ranges, w_dip, _h_dip, _tone| {
	sorted_ranges = Radix.order(ranges.keep_if(|r| r.is_finite() and r > 0.0), Radix.float)
	max_r = (sorted_ranges.last() ?? 100.0).max(val.max(tgt)).max(1.0)
	scale_x = |v| (v.max(0.0).min(max_r) / max_r * w_dip.to_f64()).to_f32_wrap()
	tokens = ["@viz.seq.3", "@viz.seq.2", "@viz.seq.1"]
	var $rx = []
	var $rw = []
	var $rf = []
	var $prev = 0.0.F32
	var $idx = 0.U64
	for r in sorted_ranges {
		end_x = scale_x(r)
		$rx = $rx.append($prev)
		$rw = $rw.append((end_x - $prev).max(0.0))
		$rf = $rf.append(Token(tokens.get($idx.min(2)) ?? "@viz.seq.1"))
		$prev = end_x
		$idx = $idx + 1
	}
	{ range_x: $rx, range_w: $rw, range_fills: $rf, val_w: scale_x(val), tgt_x: scale_x(tgt) }
}

compute_win_loss : List(F64), F32, F32, Str, Str -> RectMarkColumns
compute_win_loss = |raw, w_dip, h_dip, pos_tok, neg_tok| {
	finite = raw.keep_if(|v| v.is_finite())
	n = finite.len()
	if n == 0 {
		return { x: [], y: [], w: [], h: [], fills: [] }
	}
	gap = 1.5.F32
	total_gap = gap * (if (n > 1) (n - 1).to_f32() else 0.0)
	bar_w = ((w_dip - total_gap) / n.to_f32()).max(1.0)
	mid_y = h_dip * 0.5
	half_h = (mid_y - 2.0).max(2.0)
	var $xs = List.with_capacity(n)
	var $ys = List.with_capacity(n)
	var $ws = List.with_capacity(n)
	var $hs = List.with_capacity(n)
	var $fills = List.with_capacity(n)
	var $idx = 0.U64
	for v in finite {
		bx = $idx.to_f32() * (bar_w + gap)
		if v > 0.0 {
			$xs = $xs.append(bx)
			$ys = $ys.append(mid_y - half_h)
			$ws = $ws.append(bar_w)
			$hs = $hs.append(half_h)
			$fills = $fills.append(Token(pos_tok))
		} else if v < 0.0 {
			$xs = $xs.append(bx)
			$ys = $ys.append(mid_y)
			$ws = $ws.append(bar_w)
			$hs = $hs.append(half_h)
			$fills = $fills.append(Token(neg_tok))
		}
		$idx = $idx + 1
	}
	{ x: $xs, y: $ys, w: $ws, h: $hs, fills: $fills }
}

# --- Line & Area chart computations ---

LineChartComputed : {
	x_ticks : List(ChartCore.Tick),
	y_ticks : List(ChartCore.Tick),
	lines_geom : Canvas.GeometrySource,
	line_strokes : List(Canvas.MarkColor),
	dash_indices : List(U32),
	series_labels : List(Str),
	series_keys : List(Str),
	dot_picks : List(Viz.Pick),
	dot_x : List(F32),
	dot_y : List(F32),
	dot_fills : List(Canvas.MarkColor),
	band_x : List(F32),
	band_y : List(F32),
	band_w : List(F32),
	band_h : List(F32),
	band_fills : List(Canvas.MarkColor),
	ref_x : List(F32),
	ref_y : List(F32),
	ref_runs : List(U32),
	ref_strokes : List(Canvas.MarkColor),
}

compute_line_chart : List(Charts.LineSeries), ChartCore.SeriesVisibility, ChartCore.PlotFrame, [NumericX, TimeX], [LinearY, LogY], ChartCore.CurveKind, Charts.DecimatePolicy, List(Charts.ReferenceLine), List(Charts.ReferenceBand), Bool -> LineChartComputed
compute_line_chart = |all_series, vis, frame, x_kind, y_kind, curve, decimate_policy, ref_lines, ref_bands, enabled| {
	visible = all_series.keep_if(|s| vis.is_visible(s.key))
	plot = frame.plot
	(xmin, xmax, ymin, ymax) = series_extents(visible, y_kind == LogY)
	x_spec : ChartCore.ScaleSpec
	x_spec = match x_kind {
		NumericX => LinearScale({ min: xmin, max: xmax })
		TimeX => TimeScale({ start_ms: xmin.round_to_i64_try() ?? 0, end_ms: xmax.round_to_i64_try() ?? 1000 })
	}
	y_spec : ChartCore.ScaleSpec
	y_spec = match y_kind {
		LinearY => LinearScale({ min: ymin, max: ymax })
		LogY => LogScale({ min: ymin.max(1.0e-6), max: ymax.max(ymin.max(1.0e-6) * 10.0) })
	}
	x_scale = ChartCore.Scale.nice(ChartCore.Scale.build(x_spec, (plot.x.to_f64(), (plot.x + plot.w).to_f64())) ?? fallback_scale(), 6)
	y_scale = ChartCore.Scale.nice(ChartCore.Scale.build(y_spec, ((plot.y + plot.h).to_f64(), plot.y.to_f64())) ?? fallback_scale(), 5)
	target_pts = (plot.w.to_f64() * 1.5).round_to_i64_try().map_ok(|v| v.max(64).to_u64_wrap()) ?? 512
	var $features = []
	var $strokes = []
	var $dash_idx = []
	var $labels = []
	var $keys = []
	var $picks = []
	var $dot_x = []
	var $dot_y = []
	var $dot_fills = []
	var $idx = 0.U64
	for s in visible {
		ch = ChartCore.series_channel($idx)
		tok = if (s.token.is_empty()) ch.token else s.token
		decimated = match decimate_policy {
			NoDecimate => s.points
			AutoDecimate => if (s.points.len() > target_pts) ChartCore.decimate_min_max(s.points, target_pts) else s.points
			FixedDecimate(Lttb) => ChartCore.decimate_lttb(s.points, target_pts)
			FixedDecimate(MinMax) => ChartCore.decimate_min_max(s.points, target_pts)
		}
		mapped = decimated.keep_if(|p| p.x.is_finite() and p.y.is_finite()).map(
			|p| {
				x: ChartCore.Scale.forward(x_scale, p.x).to_f32_wrap(),
				y: ChartCore.Scale.forward(y_scale, p.y).to_f32_wrap(),
			},
		)
		els = curve_to_path_local(mapped, curve)
		if els.len() >= 2 {
			$features = $features.append({ id: $idx.to_u32_wrap(), path: els })
			$strokes = $strokes.append(Token(tok))
			$dash_idx = $dash_idx.append((($idx // 8).rem_by(4)).to_u32_wrap())
			$labels = $labels.append(s.label)
			$keys = $keys.append(s.key)
		}
		if s.show_points or mapped.len() == 1 {
			if enabled {
				for src in decimated {
					if src.x.is_finite() and src.y.is_finite() {
						$picks = $picks.append(Part({ key: s.key, series: s.key, part: src.x.to_str() }))
					}
				}
			}
			for pt in mapped {
				$dot_x = $dot_x.append(pt.x)
				$dot_y = $dot_y.append(pt.y)
				$dot_fills = $dot_fills.append(Token(tok))
			}
		}
		$idx = $idx + 1
	}
	lines_geom =
		if $features.is_empty() {
			NoGeometry
		} else {
			match Geometry.build($features) {
				Ok(g) => InlineGeometry(g)
				Err(_) => NoGeometry
			}
		}
	# Reference bands
	var $bx = []
	var $by = []
	var $bw = []
	var $bh = []
	var $bf = []
	for band in ref_bands {
		match band.axis {
			XBand => {
				x0 = ChartCore.Scale.forward(x_scale, band.from).to_f32_wrap()
				x1 = ChartCore.Scale.forward(x_scale, band.to).to_f32_wrap()
				$bx = $bx.append(x0.min(x1))
				$by = $by.append(plot.y)
				$bw = $bw.append((x1 - x0).abs())
				$bh = $bh.append(plot.h)
				$bf = $bf.append(Token(band.token))
			}
			YBand => {
				y0 = ChartCore.Scale.forward(y_scale, band.from).to_f32_wrap()
				y1 = ChartCore.Scale.forward(y_scale, band.to).to_f32_wrap()
				$bx = $bx.append(plot.x)
				$by = $by.append(y0.min(y1))
				$bw = $bw.append(plot.w)
				$bh = $bh.append((y1 - y0).abs())
				$bf = $bf.append(Token(band.token))
			}
		}
	}
	# Reference lines
	var $rx = []
	var $ry = []
	var $rruns = []
	var $rstrokes = []
	var $rcount = 0.U32
	for rl in ref_lines {
		match rl.axis {
			XRef => {
				px = ChartCore.Scale.forward(x_scale, rl.value).to_f32_wrap()
				$rx = $rx.append(px).append(px)
				$ry = $ry.append(plot.y).append(plot.y + plot.h)
			}
			YRef => {
				py = ChartCore.Scale.forward(y_scale, rl.value).to_f32_wrap()
				$rx = $rx.append(plot.x).append(plot.x + plot.w)
				$ry = $ry.append(py).append(py)
			}
		}
		$rcount = $rcount + 2
		$rruns = $rruns.append($rcount)
		$rstrokes = $rstrokes.append(Token(rl.token))
	}
	{
		x_ticks: ChartCore.Scale.ticks(x_scale, 6),
		y_ticks: ChartCore.Scale.ticks(y_scale, 5),
		lines_geom,
		line_strokes: $strokes,
		dash_indices: $dash_idx,
		series_labels: $labels,
		series_keys: $keys,
		dot_picks: $picks,
		dot_x: $dot_x,
		dot_y: $dot_y,
		dot_fills: $dot_fills,
		band_x: $bx,
		band_y: $by,
		band_w: $bw,
		band_h: $bh,
		band_fills: $bf,
		ref_x: $rx,
		ref_y: $ry,
		ref_runs: $rruns,
		ref_strokes: $rstrokes,
	}
}

AreaChartComputed : {
	x_ticks : List(ChartCore.Tick),
	y_ticks : List(ChartCore.Tick),
	area_geom : Canvas.GeometrySource,
	area_fills : List(Canvas.MarkColor),
	line_geom : Canvas.GeometrySource,
	line_strokes : List(Canvas.MarkColor),
	series_labels : List(Str),
	keys : List(Str),
}

compute_area_chart : List(Charts.LineSeries), ChartCore.SeriesVisibility, ChartCore.PlotFrame, [NumericX, TimeX], Charts.AreaStack, ChartCore.CurveKind, Bool -> AreaChartComputed
compute_area_chart = |all_series, vis, frame, x_kind, stack_mode, curve, _gradient| {
	visible = all_series.keep_if(|s| vis.is_visible(s.key))
	plot = frame.plot
	if visible.is_empty() {
		return { x_ticks: [], y_ticks: [], area_geom: NoGeometry, area_fills: [], line_geom: NoGeometry, line_strokes: [], series_labels: [], keys: [] }
	}
	max_len = visible.fold(0.U64, |acc, s| acc.max(s.points.len()))
	(xmin, xmax, raw_ymin, raw_ymax) = series_extents(visible, Bool.False)
	# Compute stacked totals when stacked or normalized.
	var $totals = repeat_f64_local(0.0, max_len)
	for s in visible {
		var $j = 0.U64
		for p in s.points {
			prev = $totals.get($j) ?? 0.0
			$totals = list_set_f64_local($totals, $j, prev + p.y.max(0.0))
			$j = $j + 1
		}
	}
	max_stack = $totals.fold(1.0, |acc, v| acc.max(v))
	(ymin, ymax) = match stack_mode {
		OverlapArea => (raw_ymin.min(0.0), raw_ymax)
		StackedArea => (0.0, max_stack)
		NormalizedPercentArea => (0.0, 100.0)
	}
	x_spec : ChartCore.ScaleSpec
	x_spec = match x_kind {
		NumericX => LinearScale({ min: xmin, max: xmax })
		TimeX => TimeScale({ start_ms: xmin.round_to_i64_try() ?? 0, end_ms: xmax.round_to_i64_try() ?? 1000 })
	}
	x_scale = ChartCore.Scale.nice(ChartCore.Scale.build(x_spec, (plot.x.to_f64(), (plot.x + plot.w).to_f64())) ?? fallback_scale(), 6)
	y_scale = ChartCore.Scale.nice(ChartCore.Scale.build(LinearScale({ min: ymin, max: ymax }), ((plot.y + plot.h).to_f64(), plot.y.to_f64())) ?? fallback_scale(), 5)
	var $running = repeat_f64_local(0.0, max_len)
	var $area_feats = []
	var $line_feats = []
	var $fills = []
	var $strokes = []
	var $labels = []
	var $keys = []
	var $idx = 0.U64
	for s in visible {
		ch = ChartCore.series_channel($idx)
		tok = if (s.token.is_empty()) ch.token else s.token
		var $samples = []
		var $top_pts = []
		var $j = 0.U64
		for p in s.points {
			px = ChartCore.Scale.forward(x_scale, p.x).to_f32_wrap()
			base_v = $running.get($j) ?? 0.0
			(y0_dom, y1_dom, next_base) = match stack_mode {
				OverlapArea => (0.0, p.y, base_v)
				StackedArea => (base_v, base_v + p.y.max(0.0), base_v + p.y.max(0.0))
				NormalizedPercentArea => {
					tot = ($totals.get($j) ?? 1.0).max(1.0e-9)
					nv = base_v + p.y.max(0.0)
					(base_v / tot * 100.0, nv / tot * 100.0, nv)
				}
			}
			$running = list_set_f64_local($running, $j, next_base)
			y0 = ChartCore.Scale.forward(y_scale, y0_dom).to_f32_wrap()
			y1 = ChartCore.Scale.forward(y_scale, y1_dom).to_f32_wrap()
			$samples = $samples.append({ x: px, y0, y1 })
			$top_pts = $top_pts.append({ x: px, y: y1 })
			$j = $j + 1
		}
		a_els = ChartCore.area_polygon($samples, curve)
		l_els = curve_to_path_local($top_pts, curve)
		if !a_els.is_empty() and l_els.len() >= 2 {
			$area_feats = $area_feats.append({ id: $idx.to_u32_wrap(), path: a_els })
			$line_feats = $line_feats.append({ id: $idx.to_u32_wrap(), path: l_els })
			$fills = $fills.append(Token("${tok}*0.28"))
			$strokes = $strokes.append(Token(tok))
			$keys = $keys.append(s.key)
			$labels = $labels.append(s.label)
		}
		$idx = $idx + 1
	}
	area_geom = match Geometry.build($area_feats) {
		Ok(g) if !$area_feats.is_empty() => InlineGeometry(g)
		_ => NoGeometry
	}
	line_geom = match Geometry.build($line_feats) {
		Ok(g) if !$line_feats.is_empty() => InlineGeometry(g)
		_ => NoGeometry
	}
	{
		x_ticks: ChartCore.Scale.ticks(x_scale, 6),
		y_ticks: ChartCore.Scale.ticks(y_scale, 5),
		area_geom,
		area_fills: $fills,
		line_geom,
		line_strokes: $strokes,
		series_labels: $labels,
		keys: $keys,
	}
}

# --- Bar chart computation ---

bar_frame : F32, F32, Charts.BarOrientation, Bool, Bool -> ChartCore.PlotFrame
bar_frame = |width, height, orientation, has_x_title, has_y_title| ChartCore.PlotFrame.compute({ width, height, has_x_title, has_y_title, margins: if (orientation == HorizontalBars) ChartCore.Margins.{ left: 88 } else ChartCore.Margins.{} })

BarChartComputed : {
	x_ticks : List(ChartCore.Tick),
	y_ticks : List(ChartCore.Tick),
	x : List(F32),
	y : List(F32),
	w : List(F32),
	h : List(F32),
	fills : List(Canvas.MarkColor),

	a11y_labels : List(Str),
	lbl_x : List(F32),
	lbl_y : List(F32),
	lbl_text : List(Str),
}

empty_bar_chart : BarChartComputed
empty_bar_chart = { x_ticks: [], y_ticks: [], x: [], y: [], w: [], h: [], fills: [], a11y_labels: [], lbl_x: [], lbl_y: [], lbl_text: [] }

compute_bar_chart : List(Str), List(Str), List(Charts.BarSeries), ChartCore.SeriesVisibility, ChartCore.PlotFrame, Charts.BarOrientation, Charts.BarLayout -> Try(BarChartComputed, PlotFrame.Error)
compute_bar_chart = |categories, keys, all_series, vis, frame, orientation, layout| {
	PlotFrame.unique(keys)?
	if keys.len() != categories.len() {
		return Err(InvalidCount("categories"))
	}
	PlotFrame.unique(all_series.map(|s| s.key))?
	# Resolve the palette before applying visibility. Removing one series
	# must not assign its colour to the next series.
	visible = all_series.map_with_index(|s, i| if (s.token.is_empty()) { ..s, token: ChartCore.series_channel(i).token } else s).keep_if(|s| vis.is_visible(s.key))
	if visible.is_empty() {
		return Ok(empty_bar_chart)
	}
	for s in visible {
		if s.values.len() != keys.len() {
			return Err(InvalidCount(s.key))
		}
	}
	plot = frame.plot
	n_cats = categories.len()
	n_series = visible.len()
	# Determine value domain
	var $val_min = 0.0
	var $val_max = 0.0
	var $cat_totals = []
	for c_i in 0.U64..<n_cats {
		var $pos_sum = 0.0
		var $neg_sum = 0.0
		for s in visible {
			v = s.values.get(c_i) ?? crash "validated series length"
			if !v.is_finite() {
				return Err(NonFinite(s.key))
			}
			if layout == NormalizedBars and v < 0 {
				return Err(InvalidRange(s.key))
			}
			if layout == GroupedBars {
				$val_min = $val_min.min(v)
				$val_max = $val_max.max(v)
			} else if v >= 0.0 {
				$pos_sum = $pos_sum + v
			} else {
				$neg_sum = $neg_sum + v
			}
		}
		if layout != GroupedBars {
			key = keys.get(c_i) ?? crash "validated category"
			if !($pos_sum - $neg_sum).is_finite() {
				return Err(NonFinite(key))
			}
			if layout == NormalizedBars and $pos_sum == 0 {
				return Err(InvalidBase(key))
			}
			$val_min = $val_min.min($neg_sum)
			$val_max = $val_max.max($pos_sum)
			$cat_totals = $cat_totals.append(if ($pos_sum > 0) $pos_sum else 1.0)
		}
	}
	(dmin, dmax) =
		if layout == NormalizedBars {
			(0.0, 100.0)
		} else {
			($val_min, if ($val_max <= $val_min) $val_min + 1.0 else $val_max)
		}
	if !(dmax - dmin).is_finite() {
		return Err(InvalidRange("domain"))
	}
	(cat_range, val_range) = match orientation {
		VerticalBars => ((plot.x.to_f64(), (plot.x + plot.w).to_f64()), ((plot.y + plot.h).to_f64(), plot.y.to_f64()))
		HorizontalBars => ((plot.y.to_f64(), (plot.y + plot.h).to_f64()), (plot.x.to_f64(), (plot.x + plot.w).to_f64()))
	}
	cat_scale = ChartCore.Scale.build(BandScale({ categories, padding_inner: 0.22, padding_outer: 0.12 }), cat_range) ?? fallback_scale()
	val_scale = ChartCore.Scale.nice(ChartCore.Scale.build(LinearScale({ min: dmin, max: dmax }), val_range) ?? fallback_scale(), 5)
	bw = ChartCore.Scale.bandwidth(cat_scale)
	var $xs = []
	var $ys = []
	var $ws = []
	var $hs = []
	var $fills = []

	var $a11y = []
	var $lx = []
	var $ly = []
	var $lt = []
	for c_i in 0.U64..<n_cats {
		cat_name = categories.get(c_i) ?? ""
		band_start = ChartCore.Scale.forward(cat_scale, c_i.to_f64())
		var $pos_acc = 0.0
		var $neg_acc = 0.0
		var $s_i = 0.U64
		for s in visible {
			raw_v = s.values.get(c_i) ?? crash "validated series length"
			(v0, v1) = match layout {
				GroupedBars => (0.0, raw_v)
				StackedBars =>
					if raw_v >= 0.0 {
						p0 = $pos_acc
						$pos_acc = $pos_acc + raw_v
						(p0, $pos_acc)
					} else {
						n0 = $neg_acc
						$neg_acc = $neg_acc + raw_v
						(n0, $neg_acc)
					}
				NormalizedBars => {
					tot = $cat_totals.get(c_i) ?? 1.0
					p0 = $pos_acc
					$pos_acc = $pos_acc + raw_v.max(0.0) / tot * 100.0
					(p0, $pos_acc)
				}
			}
			(sub_start, sub_bw) =
				if layout == GroupedBars and n_series > 1 {
					gap = (2.0.F64).min(bw / (n_series.to_f64() * 3))
					sw = (bw - gap * (n_series - 1).to_f64()) / n_series.to_f64()
					(band_start + $s_i.to_f64() * (sw + gap), sw)
				} else {
					(band_start, bw)
				}
			p_a = ChartCore.Scale.forward(val_scale, v0)
			p_b = ChartCore.Scale.forward(val_scale, v1)
			(rx, ry, rw, rh, tx, ty) = match orientation {
				VerticalBars => {
					top_y = p_a.min(p_b).to_f32_wrap()
					h_b = (p_b - p_a).abs().to_f32_wrap()
					(sub_start.to_f32_wrap(), top_y, sub_bw.to_f32_wrap(), h_b, (sub_start + sub_bw * 0.5).to_f32_wrap(), top_y - 4.0)
				}
				HorizontalBars => {
					left_x = p_a.min(p_b).to_f32_wrap()
					w_b = (p_b - p_a).abs().to_f32_wrap()
					(left_x, sub_start.to_f32_wrap(), w_b, sub_bw.to_f32_wrap(), left_x + w_b + 4.0, (sub_start + sub_bw * 0.5).to_f32_wrap())
				}
			}
			if !(rx.is_finite() and ry.is_finite() and rw.is_finite() and rh.is_finite()) {
				return Err(InvalidRange(s.key))
			}
			val_txt = Format.compact(raw_v, { max_decimals: 1 })
			$xs = $xs.append(rx)
			$ys = $ys.append(ry)
			$ws = $ws.append(rw)
			$hs = $hs.append(rh)
			$fills = $fills.append(Token(s.token))

			$a11y = $a11y.append("${cat_name}, ${s.label}: ${val_txt}")
			$lx = $lx.append(tx)
			$ly = $ly.append(ty)
			$lt = $lt.append(val_txt)
			$s_i = $s_i + 1
		}
	}
	space = if (orientation == HorizontalBars) plot.h / 18 else plot.w / 48
	count = (space.round_to_i64_try() ?? 1).max(1).to_u64_wrap().min(12)
	width = if (orientation == HorizontalBars) plot.x - 14 else (bw.to_f32_wrap() + 6).max(8)
	cat_ticks = ChartCore.Scale.ticks(cat_scale, count).map(|tick| { ..tick, label: Viz.fit_label(tick.label, width, 12) })
	val_ticks = ChartCore.Scale.ticks(val_scale, 5)
	(x_ticks, y_ticks) = match orientation {
		VerticalBars => (cat_ticks, val_ticks)
		HorizontalBars => (val_ticks, cat_ticks)
	}
	Ok({ x_ticks, y_ticks, x: $xs, y: $ys, w: $ws, h: $hs, fills: $fills, a11y_labels: $a11y, lbl_x: $lx, lbl_y: $ly, lbl_text: $lt })
}

# --- Histogram computation ---

HistogramComputed : {
	bins : List(ChartCore.Bin),
	x_ticks : List(ChartCore.Tick),
	y_ticks : List(ChartCore.Tick),
	x : List(F32),
	y : List(F32),
	w : List(F32),
	h : List(F32),
	a11y_labels : List(Str),
	mean_x : List(F32),
	mean_y : List(F32),
	mean_runs : List(U32),
}

compute_histogram_chart : List(F64), ChartCore.BinProps, Charts.HistogramMetric, ChartCore.PlotFrame -> HistogramComputed
compute_histogram_chart = |values, bin_props, metric, frame| {
	bins = ChartCore.histogram_bins(values, bin_props)
	if bins.is_empty() {
		return { bins: [], x_ticks: [], y_ticks: [], x: [], y: [], w: [], h: [], a11y_labels: [], mean_x: [], mean_y: [], mean_runs: [] }
	}
	plot = frame.plot
	xmin = (bins.first() ?? ChartCore.Bin.{ x0: 0.0, x1: 1.0, count: 0, density: 0.0 }).x0
	xmax = (bins.last() ?? ChartCore.Bin.{ x0: 0.0, x1: 1.0, count: 0, density: 0.0 }).x1
	metric_val = |b| match metric {
		CountMetric => b.count.to_f64()
		DensityMetric => b.density
	}
	ymax = bins.fold(1.0e-6, |acc, b| acc.max(metric_val(b)))
	x_scale = ChartCore.Scale.build(LinearScale({ min: xmin, max: xmax }), (plot.x.to_f64(), (plot.x + plot.w).to_f64())) ?? fallback_scale()
	y_scale = ChartCore.Scale.nice(ChartCore.Scale.build(LinearScale({ min: 0.0, max: ymax }), ((plot.y + plot.h).to_f64(), plot.y.to_f64())) ?? fallback_scale(), 5)
	base_y = ChartCore.Scale.forward(y_scale, 0.0).to_f32_wrap()
	var $xs = []
	var $ys = []
	var $ws = []
	var $hs = []
	var $a11y = []
	for b in bins {
		x0 = ChartCore.Scale.forward(x_scale, b.x0).to_f32_wrap()
		x1 = ChartCore.Scale.forward(x_scale, b.x1).to_f32_wrap()
		top_y = ChartCore.Scale.forward(y_scale, metric_val(b)).to_f32_wrap()
		$xs = $xs.append(x0 + 0.5)
		$ys = $ys.append(top_y)
		$ws = $ws.append((x1 - x0 - 1.0).max(1.0))
		$hs = $hs.append((base_y - top_y).max(0.0))
		close = if ($a11y.len() + 1 == bins.len()) "]" else ")"
		$a11y = $a11y.append("[${Format.number(b.x0, {})}, ${Format.number(b.x1, {})}${close} · ${b.count.to_str()}")
	}
	finite = values.keep_if(|v| v.is_finite())
	mean = if (finite.is_empty()) 0.0 else finite.fold(0.0, |acc, v| acc + v) / finite.len().to_f64()
	mx = ChartCore.Scale.forward(x_scale, mean).to_f32_wrap()
	{
		bins,
		x_ticks: ChartCore.Scale.ticks(x_scale, 6),
		y_ticks: ChartCore.Scale.ticks(y_scale, 5),
		x: $xs,
		y: $ys,
		w: $ws,
		h: $hs,
		a11y_labels: $a11y,
		mean_x: [mx, mx],
		mean_y: [plot.y, plot.y + plot.h],
		mean_runs: [2.U32],
	}
}

# --- Scatter & Bubble computation ---

ScatterComputed : {
	x_ticks : List(ChartCore.Tick),
	y_ticks : List(ChartCore.Tick),
	x : List(F32),
	y : List(F32),
	sizes : List(F32),
	fills : List(Canvas.MarkColor),
	strokes : List(Canvas.MarkColor),
	a11y_labels : List(Str),
	lbl_x : List(F32),
	lbl_y : List(F32),
	lbl_text : List(Str),
	trend_x : List(F32),
	trend_y : List(F32),
	trend_runs : List(U32),
}

render_scatter_or_bubble : Signal(ctx, List(Charts.ScatterSeries)), FluentLayout.GraphicDescription(ctx), Look.Width, Look.SizeSpec, (F32, F32), Bool, Bool, Bool, Str, Str, Signal(ctx, ChartCore.SeriesVisibility), Charts.ChartBehavior(ctx), List(Charts.ExtraLayer(ctx)) -> Elem(ctx)
render_scatter_or_bubble = |series_sig, description, width, height, size_range, is_bubble, show_trend, show_labels, x_title, y_title, visibility, behavior, extra_layers| {
	make_frame = |w_dip, h_dip| ChartCore.PlotFrame.compute({
		width: w_dip,
		height: h_dip,
		has_x_title: !x_title.is_empty(),
		has_y_title: !y_title.is_empty(),
	})
	extra_specs = extra_layers.map(compile_extra_layer)
	if !needs_responsive_size(width, height) {
		frame = make_frame(width_dip_hint(width, 640.0), height_dip_hint(height, 280.0))
		build_scatter_or_bubble_view(
			Signals.const(frame),
			NoHandler,
			series_sig,
			description,
			width,
			height,
			size_range,
			is_bubble,
			show_trend,
			show_labels,
			x_title,
			y_title,
			visibility,
			behavior,
			extra_specs,
		)
	} else {
		Signals.state(
			initial_chart_size,
			|sz| {
				frame_sig = sz.signal().map(
					|measured| {
						dims = resolve_chart_dims(width, height, 640.0, 280.0, measured)
						make_frame(dims.width, dims.height)
					},
				)
				build_scatter_or_bubble_view(
					frame_sig,
					Handle(sz.set_value(update_chart_size)),
					series_sig.lift(),
					lift_description(description),
					width,
					height,
					size_range,
					is_bubble,
					show_trend,
					show_labels,
					x_title,
					y_title,
					visibility.lift(),
					lift_behavior(behavior),
					extra_specs.map(lift_extra_layer),
				)
			},
		)
	}
}

build_scatter_or_bubble_view :
	Signal(ctx, ChartCore.PlotFrame), [NoHandler, Handle(HandlerOf(ctx, Canvas.Size))], Signal(ctx, List(Charts.ScatterSeries)), FluentLayout.GraphicDescription(ctx), Look.Width, Look.SizeSpec, (F32, F32), Bool, Bool, Bool, Str, Str, Signal(ctx, ChartCore.SeriesVisibility), Charts.ChartBehavior(ctx), List(ExtraLayerSpec(ctx)) -> Elem(ctx)
build_scatter_or_bubble_view = |frame_sig, on_size, series_sig, description, width, height, size_range, is_bubble, show_trend, show_labels, x_title, y_title, visibility, behavior, extra_specs| {
	state = { list: series_sig, vis: visibility, frame: frame_sig }.Signals.Signal.map(
		|{ list, vis, frame }| compute_scatter(list, vis, frame, size_range, is_bubble),
	)
	x_axes = ChartCore.PlotFrame.axis_layers_s(
		frame_sig,
		{ placement: BottomAxis, title: x_title, show_gridlines: Bool.True },
		state.map(|s| s.x_ticks),
	)
	y_axes = ChartCore.PlotFrame.axis_layers_s(
		frame_sig,
		{ placement: LeftAxis, title: y_title, show_gridlines: Bool.True },
		state.map(|s| s.y_ticks),
	)
	clip_sig = frame_sig.map(ChartCore.PlotFrame.clip)
	var $data_layers = [
		Primitive.LayerProps.{
			key: if (is_bubble) "bubble-points" else "scatter-points",
			kind: Symbols({
				symbol: Signals.const(InlineGeometry(Geometry.unit_circle)),
				x: state.map(|s| s.x),
				y: state.map(|s| s.y),
				size: PerMark(state.map(|s| s.sizes)),
				size_space: Screen,
			}),
			fill: PerMark(state.map(|s| s.fills)),
			stroke: PerMark(state.map(|s| s.strokes)),
			stroke_width: Same(Signals.const(if (is_bubble) 1.5 else 0.0)),
			hover: Hover(Signals.const(Primitive.HoverStyle.{ stroke: Token("@accent.default") })),
			clip: Clip(clip_sig),
			pick: PickBounds,
			a11y: Labelled({
				name: if (is_bubble) "Bubbles" else "Points",
				role_description: "point",
				labels: state.map(|s| s.a11y_labels),
			}),
		},
	]
	if show_trend {
		$data_layers = $data_layers.append(
			Primitive.LayerProps.{
				key: "scatter-trend",
				kind: Lines({
					x: state.map(|s| s.trend_x),
					y: state.map(|s| s.trend_y),
					runs: state.map(|s| s.trend_runs),
				}),
				stroke: Same(Signals.const(Token("@viz.axis"))),
				stroke_width: Same(Signals.const(1.5)),
				dash: [5.0, 3.0],
				clip: Clip(clip_sig),
			},
		)
	}
	if show_labels {
		$data_layers = $data_layers.append(
			Primitive.LayerProps.{
				key: "scatter-labels",
				kind: Labels({
					x: state.map(|s| s.lbl_x),
					y: state.map(|s| s.lbl_y),
					text: state.map(|s| s.lbl_text),
					font_size: Same(Signals.const(10.5)),
					anchor: Bottom,
					offset_y: -4.0,
				}),
				fill: Same(Signals.const(Token("@viz.label"))),
				clip: Clip(clip_sig),
			},
		)
	}
	mount_chart_canvas_s(frame_sig, on_size, width, height, description, behavior, $data_layers, x_axes.concat(y_axes), extra_specs, || series_sig.map2(visibility, |list, vis| [{ layer: if (is_bubble) "bubble-points" else "scatter-points", picks: scatter_picks(list, vis) }]))
}

compute_scatter : List(Charts.ScatterSeries), ChartCore.SeriesVisibility, ChartCore.PlotFrame, (F32, F32), Bool -> ScatterComputed
compute_scatter = |all_series, vis, frame, (min_sz, max_sz), is_bubble| {
	visible = all_series.keep_if(|s| vis.is_visible(s.key))
	plot = frame.plot
	var $has_any = Bool.False
	var $xmin = 0.0
	var $xmax = 1.0
	var $ymin = 0.0
	var $ymax = 1.0
	var $smin = 0.0
	var $smax = 1.0
	var $sum_x = 0.0
	var $sum_y = 0.0
	var $count = 0.U64
	for s in visible {
		for p in s.points {
			if p.x.is_finite() and p.y.is_finite() {
				if !$has_any {
					$xmin = p.x
					$xmax = p.x
					$ymin = p.y
					$ymax = p.y
					$smin = p.size.max(0.0)
					$smax = p.size.max(0.0)
					$has_any = Bool.True
				} else {
					$xmin = $xmin.min(p.x)
					$xmax = $xmax.max(p.x)
					$ymin = $ymin.min(p.y)
					$ymax = $ymax.max(p.y)
					$smin = $smin.min(p.size.max(0.0))
					$smax = $smax.max(p.size.max(0.0))
				}
				$sum_x = $sum_x + p.x
				$sum_y = $sum_y + p.y
				$count = $count + 1
			}
		}
	}
	if !$has_any {
		return { x_ticks: [], y_ticks: [], x: [], y: [], sizes: [], fills: [], strokes: [], a11y_labels: [], lbl_x: [], lbl_y: [], lbl_text: [], trend_x: [], trend_y: [], trend_runs: [] }
	}
	x_scale = ChartCore.Scale.nice(ChartCore.Scale.build(LinearScale({ min: $xmin, max: $xmax }), (plot.x.to_f64(), (plot.x + plot.w).to_f64())) ?? fallback_scale(), 6)
	y_scale = ChartCore.Scale.nice(ChartCore.Scale.build(LinearScale({ min: $ymin, max: $ymax }), ((plot.y + plot.h).to_f64(), plot.y.to_f64())) ?? fallback_scale(), 5)
	s_scale = ChartCore.Scale.build(SqrtScale({ min: $smin, max: if ($smax <= $smin) $smin + 1.0 else $smax, clamp: Bool.True }), (min_sz.to_f64(), max_sz.to_f64())) ?? fallback_scale()
	var $xs = []
	var $ys = []
	var $sizes = []
	var $fills = []
	var $strokes = []
	var $a11y = []
	var $lx = []
	var $ly = []
	var $lt = []
	var $s_idx = 0.U64
	for s in visible {
		ch = ChartCore.series_channel($s_idx)
		tok = if (s.token.is_empty()) ch.token else s.token
		fill_tok = if (is_bubble) "${tok}*0.65" else tok
		for p in s.points {
			if p.x.is_finite() and p.y.is_finite() {
				px = ChartCore.Scale.forward(x_scale, p.x).to_f32_wrap()
				py = ChartCore.Scale.forward(y_scale, p.y).to_f32_wrap()
				sz = if (is_bubble) ChartCore.Scale.forward(s_scale, p.size.max(0.0)).to_f32_wrap() else min_sz
				$xs = $xs.append(px)
				$ys = $ys.append(py)
				$sizes = $sizes.append(sz)
				$fills = $fills.append(Token(fill_tok))
				$strokes = $strokes.append(Token(tok))
				lbl = if (p.label.is_empty()) "${s.label}: (${Format.number(p.x, {})}, ${Format.number(p.y, {})})" else p.label
				$a11y = $a11y.append(lbl)
				if !p.label.is_empty() {
					$lx = $lx.append(px)
					$ly = $ly.append(py)
					$lt = $lt.append(p.label)
				}
			}
		}
		$s_idx = $s_idx + 1
	}
	# OLS regression trendline
	(tx, ty, truns) =
		if $count >= 2 {
			mean_x = $sum_x / $count.to_f64()
			mean_y = $sum_y / $count.to_f64()
			var $sxx = 0.0
			var $sxy = 0.0
			for s in visible {
				for p in s.points {
					if p.x.is_finite() and p.y.is_finite() {
						dx = p.x - mean_x
						$sxx = $sxx + dx * dx
						$sxy = $sxy + dx * (p.y - mean_y)
					}
				}
			}
			if $sxx > 1.0e-12 {
				slope = $sxy / $sxx
				intercept = mean_y - slope * mean_x
				(dlo, dhi) = ChartCore.Scale.domain_bounds(x_scale)
				x0 = ChartCore.Scale.forward(x_scale, dlo).to_f32_wrap()
				x1 = ChartCore.Scale.forward(x_scale, dhi).to_f32_wrap()
				y0 = ChartCore.Scale.forward(y_scale, intercept + slope * dlo).to_f32_wrap()
				y1 = ChartCore.Scale.forward(y_scale, intercept + slope * dhi).to_f32_wrap()
				([x0, x1], [y0, y1], [2.U32])
			} else {
				([], [], [])
			}
		} else {
			([], [], [])
		}
	{
		x_ticks: ChartCore.Scale.ticks(x_scale, 6),
		y_ticks: ChartCore.Scale.ticks(y_scale, 5),
		x: $xs,
		y: $ys,
		sizes: $sizes,
		fills: $fills,
		strokes: $strokes,
		a11y_labels: $a11y,
		lbl_x: $lx,
		lbl_y: $ly,
		lbl_text: $lt,
		trend_x: tx,
		trend_y: ty,
		trend_runs: truns,
	}
}

# --- Donut / Pie computation ---

DonutComputed : {
	geom : Canvas.GeometrySource,
	fills : List(Canvas.MarkColor),
	labels : List(Str),
	keys : List(Str),
}

compute_donut_chart : List(Charts.PieSlice), F32, F32, F32, F32, F32, F32 -> DonutComputed
compute_donut_chart = |slices, cx, cy, inner_r, outer_r, pad_angle, corner_radius| {
	pos = slices.keep_if(|s| s.value.is_finite() and s.value > 0.0)
	total = pos.fold(0.0, |acc, s| acc + s.value)
	if total <= 0.0 {
		return { geom: NoGeometry, fills: [], labels: [], keys: [] }
	}
	var $angle = 0.0
	var $feats = []
	var $fills = []
	var $labels = []
	var $keys = []
	var $idx = 0.U64
	for s in pos {
		sweep = (s.value / total) * F64.tau
		end_a = $angle + sweep
		path = ChartCore.donut_arc({
			cx,
			cy,
			inner_r,
			outer_r,
			start_rad: $angle.to_f32_wrap(),
			end_rad: end_a.to_f32_wrap(),
			pad_angle,
			corner_radius,
		})
		if !path.is_empty() {
			ch = ChartCore.series_channel($idx)
			tok = if (s.token.is_empty()) ch.token else s.token
			$feats = $feats.append({ id: $idx.to_u32_wrap(), path })
			$fills = $fills.append(Token(tok))
			pct = Format.percent(s.value / total, { decimals: 1 })
			$keys = $keys.append(s.key)
			$labels = $labels.append("${s.label}: ${pct}")
		}
		$angle = end_a
		$idx = $idx + 1
	}
	geom = match Geometry.build($feats) {
		Ok(g) if !$feats.is_empty() => InlineGeometry(g)
		_ => NoGeometry
	}
	{ geom, fills: $fills, labels: $labels, keys: $keys }
}

# --- Heatmap computation ---

HeatmapComputed : {
	x_ticks : List(ChartCore.Tick),
	y_ticks : List(ChartCore.Tick),
	x : List(F32),
	y : List(F32),
	w : List(F32),
	h : List(F32),
	fills : List(Canvas.MarkColor),
	a11y_labels : List(Str),
	lbl_x : List(F32),
	lbl_y : List(F32),
	lbl_text : List(Str),
}

compute_heatmap : List(Str), List(Str), List(List(F64)), ChartCore.PlotFrame, Charts.HeatmapRamp -> HeatmapComputed
compute_heatmap = |x_labels, y_labels, grid, frame, ramp| {
	if x_labels.is_empty() or y_labels.is_empty() or grid.is_empty() {
		return { x_ticks: [], y_ticks: [], x: [], y: [], w: [], h: [], fills: [], a11y_labels: [], lbl_x: [], lbl_y: [], lbl_text: [] }
	}
	plot = frame.plot
	x_scale = ChartCore.Scale.build(BandScale({ categories: x_labels, padding_inner: 0.06, padding_outer: 0.0 }), (plot.x.to_f64(), (plot.x + plot.w).to_f64())) ?? fallback_scale()
	y_scale = ChartCore.Scale.build(BandScale({ categories: y_labels, padding_inner: 0.06, padding_outer: 0.0 }), (plot.y.to_f64(), (plot.y + plot.h).to_f64())) ?? fallback_scale()
	var $has_v = Bool.False
	var $vmin = 0.0
	var $vmax = 1.0
	for row in grid {
		for v in row {
			if v.is_finite() {
				if !$has_v {
					$vmin = v
					$vmax = v
					$has_v = Bool.True
				} else {
					$vmin = $vmin.min(v)
					$vmax = $vmax.max(v)
				}
			}
		}
	}
	color_scale = match ramp {
		SequentialRamp => ChartCore.Scale.build(QuantizeScale({ min: $vmin, max: if ($vmax <= $vmin) $vmin + 1.0 else $vmax, bins: 5 }), (0.0, 1.0)) ?? fallback_scale()
		DivergingRamp(mid) => {
			lo = $vmin.min(mid - 1.0e-6)
			hi = $vmax.max(mid + 1.0e-6)
			ChartCore.Scale.build(DivergingScale({ min: lo, mid, max: hi }), (0.0, 1.0)) ?? fallback_scale()
		}
	}
	cw = ChartCore.Scale.bandwidth(x_scale).to_f32_wrap()
	ch = ChartCore.Scale.bandwidth(y_scale).to_f32_wrap()
	var $xs = []
	var $ys = []
	var $ws = []
	var $hs = []
	var $fills = []
	var $a11y = []
	var $lx = []
	var $ly = []
	var $lt = []
	for r_i in 0.U64..<y_labels.len() {
		y_lbl = y_labels.get(r_i) ?? ""
		row = grid.get(r_i) ?? []
		cy = (ChartCore.Scale.forward_category(y_scale, y_lbl) ?? 0.0).to_f32_wrap()
		for c_i in 0.U64..<x_labels.len() {
			x_lbl = x_labels.get(c_i) ?? ""
			v = row.get(c_i) ?? 0.0
			cx = (ChartCore.Scale.forward_category(x_scale, x_lbl) ?? 0.0).to_f32_wrap()
			bucket = ChartCore.Scale.bucket_index(color_scale, v).min(4) + 1
			tok = match ramp {
				SequentialRamp => "@viz.seq.${bucket.to_str()}"
				DivergingRamp(_) => "@viz.div.${bucket.to_str()}"
			}
			v_txt = Format.number(v, { max_decimals: 1 })
			$xs = $xs.append(cx)
			$ys = $ys.append(cy)
			$ws = $ws.append(cw)
			$hs = $hs.append(ch)
			$fills = $fills.append(Token(tok))
			$a11y = $a11y.append("${y_lbl} / ${x_lbl}: ${v_txt}")
			$lx = $lx.append(cx + cw * 0.5)
			$ly = $ly.append(cy + ch * 0.5)
			$lt = $lt.append(v_txt)
		}
	}
	{
		x_ticks: ChartCore.Scale.ticks(x_scale, 16),
		y_ticks: ChartCore.Scale.ticks(y_scale, 16),
		x: $xs,
		y: $ys,
		w: $ws,
		h: $hs,
		fills: $fills,
		a11y_labels: $a11y,
		lbl_x: $lx,
		lbl_y: $ly,
		lbl_text: $lt,
	}
}

# --- Waterfall computation ---

WaterfallComputed : {
	x_ticks : List(ChartCore.Tick),
	y_ticks : List(ChartCore.Tick),
	x : List(F32),
	y : List(F32),
	w : List(F32),
	h : List(F32),
	fills : List(Canvas.MarkColor),
	a11y_labels : List(Str),
	conn_x : List(F32),
	conn_y : List(F32),
	conn_runs : List(U32),
	lbl_x : List(F32),
	lbl_y : List(F32),
	lbl_text : List(Str),
}

compute_waterfall : List(Charts.WaterfallStep), ChartCore.PlotFrame -> WaterfallComputed
compute_waterfall = |steps, frame| {
	if steps.is_empty() {
		return { x_ticks: [], y_ticks: [], x: [], y: [], w: [], h: [], fills: [], a11y_labels: [], conn_x: [], conn_y: [], conn_runs: [], lbl_x: [], lbl_y: [], lbl_text: [] }
	}
	plot = frame.plot
	cats = steps.map(|s| s.label)
	var $running = 0.0
	var $vmin = 0.0
	var $vmax = 0.0
	var $spans = []
	for s in steps {
		(y0, y1, tok, disp) = match s.kind {
			Delta(d) => {
				start = $running
				$running = $running + d
				(start, $running, if (d >= 0.0) "@viz.positive" else "@viz.negative", d)
			}
			Subtotal | Total => (0.0, $running, "@viz.5", $running)
		}
		$vmin = $vmin.min(y0).min(y1)
		$vmax = $vmax.max(y0).max(y1)
		$spans = $spans.append({ label: s.label, y0, y1, end_val: $running, tok, disp })
	}
	x_scale = ChartCore.Scale.build(BandScale({ categories: cats, padding_inner: 0.25, padding_outer: 0.12 }), (plot.x.to_f64(), (plot.x + plot.w).to_f64())) ?? fallback_scale()
	y_scale = ChartCore.Scale.nice(ChartCore.Scale.build(LinearScale({ min: $vmin, max: if ($vmax <= $vmin) $vmin + 1.0 else $vmax }), ((plot.y + plot.h).to_f64(), plot.y.to_f64())) ?? fallback_scale(), 5)
	bw = ChartCore.Scale.bandwidth(x_scale).to_f32_wrap()
	var $xs = []
	var $ys = []
	var $ws = []
	var $hs = []
	var $fills = []
	var $a11y = []
	var $cx = []
	var $cy = []
	var $cruns = []
	var $ccount = 0.U32
	var $lx = []
	var $ly = []
	var $lt = []
	var $i = 0.U64
	for sp in $spans {
		bx = (ChartCore.Scale.forward_category(x_scale, sp.label) ?? 0.0).to_f32_wrap()
		pa = ChartCore.Scale.forward(y_scale, sp.y0).to_f32_wrap()
		pb = ChartCore.Scale.forward(y_scale, sp.y1).to_f32_wrap()
		top_y = pa.min(pb)
		bh = (pb - pa).abs().max(1.0)
		val_txt = Format.compact(sp.disp, { max_decimals: 1 })
		$xs = $xs.append(bx)
		$ys = $ys.append(top_y)
		$ws = $ws.append(bw)
		$hs = $hs.append(bh)
		$fills = $fills.append(Token(sp.tok))
		$a11y = $a11y.append("${sp.label}: ${val_txt}")
		$lx = $lx.append(bx + bw * 0.5)
		$ly = $ly.append(top_y - 4.0)
		$lt = $lt.append(val_txt)
		if $i + 1 < $spans.len() {
			next_lbl = (steps.get($i + 1) ?? Charts.WaterfallStep.{ label: "", kind: Total }).label
			next_x = (ChartCore.Scale.forward_category(x_scale, next_lbl) ?? 0.0).to_f32_wrap()
			end_y = ChartCore.Scale.forward(y_scale, sp.end_val).to_f32_wrap()
			$cx = $cx.append(bx + bw).append(next_x)
			$cy = $cy.append(end_y).append(end_y)
			$ccount = $ccount + 2
			$cruns = $cruns.append($ccount)
		}
		$i = $i + 1
	}
	{
		x_ticks: ChartCore.Scale.ticks(x_scale, 12),
		y_ticks: ChartCore.Scale.ticks(y_scale, 5),
		x: $xs,
		y: $ys,
		w: $ws,
		h: $hs,
		fills: $fills,
		a11y_labels: $a11y,
		conn_x: $cx,
		conn_y: $cy,
		conn_runs: $cruns,
		lbl_x: $lx,
		lbl_y: $ly,
		lbl_text: $lt,
	}
}

# --- Box plot computation ---

BoxPlotComputed : {
	keys : List(Str),
	x_ticks : List(ChartCore.Tick),
	y_ticks : List(ChartCore.Tick),
	whisk_x : List(F32),
	whisk_y : List(F32),
	whisk_runs : List(U32),
	box_x : List(F32),
	box_y : List(F32),
	box_w : List(F32),
	box_h : List(F32),
	box_fills : List(Canvas.MarkColor),
	box_strokes : List(Canvas.MarkColor),
	med_x : List(F32),
	med_y : List(F32),
	med_runs : List(U32),
	out_x : List(F32),
	out_y : List(F32),
	a11y_labels : List(Str),
}

compute_box_plot : List(Charts.BoxGroup), ChartCore.PlotFrame -> BoxPlotComputed
compute_box_plot = |groups, frame| {
	if groups.is_empty() {
		return { keys: [], x_ticks: [], y_ticks: [], whisk_x: [], whisk_y: [], whisk_runs: [], box_x: [], box_y: [], box_w: [], box_h: [], box_fills: [], box_strokes: [], med_x: [], med_y: [], med_runs: [], out_x: [], out_y: [], a11y_labels: [] }
	}
	plot = frame.plot
	cats = groups.map(|g| g.label)
	var $summaries = []
	var $has_v = Bool.False
	var $vmin = 0.0
	var $vmax = 1.0
	for g in groups {
		match Charts.compute_box_summary(g.values) {
			Ok(sum) => {
				$summaries = $summaries.append({ key: if (g.key.is_empty()) g.label else g.key, label: g.label, sum })
				for v in g.values {
					if v.is_finite() {
						if !$has_v {
							$vmin = v
							$vmax = v
							$has_v = Bool.True
						} else {
							$vmin = $vmin.min(v)
							$vmax = $vmax.max(v)
						}
					}
				}
			}
			Err(_) => {}
		}
	}
	if !$has_v {
		return { keys: [], x_ticks: [], y_ticks: [], whisk_x: [], whisk_y: [], whisk_runs: [], box_x: [], box_y: [], box_w: [], box_h: [], box_fills: [], box_strokes: [], med_x: [], med_y: [], med_runs: [], out_x: [], out_y: [], a11y_labels: [] }
	}
	x_scale = ChartCore.Scale.build(BandScale({ categories: cats, padding_inner: 0.35, padding_outer: 0.2 }), (plot.x.to_f64(), (plot.x + plot.w).to_f64())) ?? fallback_scale()
	y_scale = ChartCore.Scale.nice(ChartCore.Scale.build(LinearScale({ min: $vmin, max: $vmax }), ((plot.y + plot.h).to_f64(), plot.y.to_f64())) ?? fallback_scale(), 5)
	bw = ChartCore.Scale.bandwidth(x_scale).to_f32_wrap()
	var $wx = []
	var $wy = []
	var $wruns = []
	var $wcnt = 0.U32
	var $bx = []
	var $by = []
	var $bw_l = []
	var $bh = []
	var $bfills = []
	var $bstrokes = []
	var $mx = []
	var $my = []
	var $mruns = []
	var $mcnt = 0.U32
	var $ox = []
	var $oy = []
	var $a11y = []
	var $idx = 0.U64
	for entry in $summaries {
		ch = ChartCore.series_channel($idx)
		left = (ChartCore.Scale.forward_category(x_scale, entry.label) ?? 0.0).to_f32_wrap()
		cx = left + bw * 0.5
		cap_half = bw * 0.25
		y_min = ChartCore.Scale.forward(y_scale, entry.sum.min_whisker).to_f32_wrap()
		y_q1 = ChartCore.Scale.forward(y_scale, entry.sum.q1).to_f32_wrap()
		y_med = ChartCore.Scale.forward(y_scale, entry.sum.median).to_f32_wrap()
		y_q3 = ChartCore.Scale.forward(y_scale, entry.sum.q3).to_f32_wrap()
		y_max = ChartCore.Scale.forward(y_scale, entry.sum.max_whisker).to_f32_wrap()
		# Whisker stem + caps
		$wx = $wx.append(cx).append(cx).append(cx - cap_half).append(cx + cap_half).append(cx - cap_half).append(cx + cap_half)
		$wy = $wy.append(y_min).append(y_max).append(y_min).append(y_min).append(y_max).append(y_max)
		$wruns = $wruns.append($wcnt + 2).append($wcnt + 4).append($wcnt + 6)
		$wcnt = $wcnt + 6
		# IQR box
		$bx = $bx.append(left)
		$by = $by.append(y_q3.min(y_q1))
		$bw_l = $bw_l.append(bw)
		$bh = $bh.append((y_q1 - y_q3).abs().max(2.0))
		$bfills = $bfills.append(Token("${ch.token}*0.35"))
		$bstrokes = $bstrokes.append(Token(ch.token))
		# Median bar
		$mx = $mx.append(left).append(left + bw)
		$my = $my.append(y_med).append(y_med)
		$mcnt = $mcnt + 2
		$mruns = $mruns.append($mcnt)
		# Outliers
		for o in entry.sum.outliers {
			$ox = $ox.append(cx)
			$oy = $oy.append(ChartCore.Scale.forward(y_scale, o).to_f32_wrap())
		}
		$a11y = $a11y.append("${entry.label}: median ${Format.number(entry.sum.median, {})}, IQR ${Format.number(entry.sum.q1, {})}-${Format.number(entry.sum.q3, {})}")
		$idx = $idx + 1
	}
	{
		keys: $summaries.map(|entry| entry.key),
		x_ticks: ChartCore.Scale.ticks(x_scale, 12),
		y_ticks: ChartCore.Scale.ticks(y_scale, 5),
		whisk_x: $wx,
		whisk_y: $wy,
		whisk_runs: $wruns,
		box_x: $bx,
		box_y: $by,
		box_w: $bw_l,
		box_h: $bh,
		box_fills: $bfills,
		box_strokes: $bstrokes,
		med_x: $mx,
		med_y: $my,
		med_runs: $mruns,
		out_x: $ox,
		out_y: $oy,
		a11y_labels: $a11y,
	}
}

# --- Gantt timeline computation ---

GanttComputed : {
	x_ticks : List(ChartCore.Tick),
	y_ticks : List(ChartCore.Tick),
	task_x : List(F32),
	task_y : List(F32),
	task_w : List(F32),
	task_h : List(F32),
	task_fills : List(Canvas.MarkColor),
	prog_x : List(F32),
	prog_y : List(F32),
	prog_w : List(F32),
	prog_h : List(F32),
	prog_fills : List(Canvas.MarkColor),
	mile_x : List(F32),
	mile_y : List(F32),
	dep_x : List(F32),
	dep_y : List(F32),
	dep_runs : List(U32),
	arrow_geom : Canvas.GeometrySource,
	a11y_labels : List(Str),
}

compute_gantt : List(Charts.GanttTask), List(Charts.GanttDependency), ChartCore.PlotFrame -> GanttComputed
compute_gantt = |tasks, deps, frame| {
	if tasks.is_empty() {
		return { x_ticks: [], y_ticks: [], task_x: [], task_y: [], task_w: [], task_h: [], task_fills: [], prog_x: [], prog_y: [], prog_w: [], prog_h: [], prog_fills: [], mile_x: [], mile_y: [], dep_x: [], dep_y: [], dep_runs: [], arrow_geom: NoGeometry, a11y_labels: [] }
	}
	plot = frame.plot
	first_t = tasks.get(0) ?? Charts.GanttTask.{ id: 0, label: "", start_ms: 0, end_ms: 86_400_000 }
	var $tmin = first_t.start_ms
	var $tmax = first_t.end_ms
	for t in tasks {
		$tmin = $tmin.min(t.start_ms).min(t.end_ms)
		$tmax = $tmax.max(t.start_ms).max(t.end_ms)
	}
	if $tmax <= $tmin {
		$tmax = $tmin + 86_400_000
	}
	cats = tasks.map(|t| t.label)
	x_scale = ChartCore.Scale.build(TimeScale({ start_ms: $tmin, end_ms: $tmax }), (plot.x.to_f64(), (plot.x + plot.w).to_f64())) ?? fallback_scale()
	y_scale = ChartCore.Scale.build(BandScale({ categories: cats, padding_inner: 0.28, padding_outer: 0.14 }), (plot.y.to_f64(), (plot.y + plot.h).to_f64())) ?? fallback_scale()
	bh = ChartCore.Scale.bandwidth(y_scale).to_f32_wrap()
	var $tx = []
	var $ty = []
	var $tw = []
	var $th = []
	var $tf = []
	var $px = []
	var $py = []
	var $pw = []
	var $ph = []
	var $pf = []
	var $mx = []
	var $my = []
	var $a11y = []
	var $boxes = []
	for t in tasks {
		x0 = ChartCore.Scale.forward(x_scale, t.start_ms.to_f64()).to_f32_wrap()
		x1 = ChartCore.Scale.forward(x_scale, t.end_ms.to_f64()).to_f32_wrap()
		y0 = (ChartCore.Scale.forward_category(y_scale, t.label) ?? plot.y.to_f64()).to_f32_wrap()
		ch = ChartCore.series_channel(t.group)
		$boxes = $boxes.append({ id: t.id, x0, x1: x1.max(x0 + 4.0), cy: y0 + bh * 0.5 })
		if t.milestone {
			$mx = $mx.append(x0)
			$my = $my.append(y0 + bh * 0.5)
		} else {
			bar_w = (x1 - x0).max(4.0)
			$tx = $tx.append(x0)
			$ty = $ty.append(y0)
			$tw = $tw.append(bar_w)
			$th = $th.append(bh)
			$tf = $tf.append(Token("${ch.token}*0.35"))
			clamped_p = t.progress.max(0.0).min(1.0)
			if clamped_p > 0.0 {
				$px = $px.append(x0)
				$py = $py.append(y0)
				$pw = $pw.append(bar_w * clamped_p)
				$ph = $ph.append(bh)
				$pf = $pf.append(Token(ch.token))
			}
		}
		$a11y = $a11y.append("${t.label}: ${Format.date_iso(t.start_ms, {})} to ${Format.date_iso(t.end_ms, {})}")
	}
	var $dx = []
	var $dy = []
	var $druns = []
	var $dcnt = 0.U32
	var $arrow_feats = []
	var $a_id = 0.U32
	for dep in deps {
		from_b = $boxes.find_first(|b| b.id == dep.from_id)
		to_b = $boxes.find_first(|b| b.id == dep.to_id)
		match (from_b, to_b) {
			(Ok(f), Ok(t)) => {
				mid_x = (f.x1 + t.x0) * 0.5
				$dx = $dx.append(f.x1).append(mid_x).append(mid_x).append(t.x0)
				$dy = $dy.append(f.cy).append(f.cy).append(t.cy).append(t.cy)
				$dcnt = $dcnt + 4
				$druns = $druns.append($dcnt)
				$arrow_feats = $arrow_feats.append({ id: $a_id, path: ChartCore.arrow_head({ tip_x: t.x0, tip_y: t.cy, angle_rad: 0.0, length: 6.0, half_width: 3.0 }) })
				$a_id = $a_id + 1
			}
			_ => {}
		}
	}
	arrow_geom = match Geometry.build($arrow_feats) {
		Ok(g) if !$arrow_feats.is_empty() => InlineGeometry(g)
		_ => NoGeometry
	}
	{
		x_ticks: ChartCore.Scale.ticks(x_scale, 6),
		y_ticks: ChartCore.Scale.ticks(y_scale, 20),
		task_x: $tx,
		task_y: $ty,
		task_w: $tw,
		task_h: $th,
		task_fills: $tf,
		prog_x: $px,
		prog_y: $py,
		prog_w: $pw,
		prog_h: $ph,
		prog_fills: $pf,
		mile_x: $mx,
		mile_y: $my,
		dep_x: $dx,
		dep_y: $dy,
		dep_runs: $druns,
		arrow_geom,
		a11y_labels: $a11y,
	}
}

# --- Shared local helpers ---

series_extents : List(Charts.LineSeries), Bool -> (F64, F64, F64, F64)
series_extents = |series, positive_y| {
	var $has = Bool.False
	var $xmin = 0.0
	var $xmax = 1.0
	var $ymin = if (positive_y) 1.0 else 0.0
	var $ymax = if (positive_y) 10.0 else 1.0
	for s in series {
		for p in s.points {
			if p.x.is_finite() and p.y.is_finite() and (!positive_y or p.y > 0.0) {
				if !$has {
					$xmin = p.x
					$xmax = p.x
					$ymin = p.y
					$ymax = p.y
					$has = Bool.True
				} else {
					$xmin = $xmin.min(p.x)
					$xmax = $xmax.max(p.x)
					$ymin = $ymin.min(p.y)
					$ymax = $ymax.max(p.y)
				}
			}
		}
	}
	($xmin, $xmax, $ymin, $ymax)
}

curve_to_path_local : List({ x : F32, y : F32 }), ChartCore.CurveKind -> List(Geometry.PathEl)
curve_to_path_local = |pts, curve| match curve {
	LinearCurve => {
		var $out = List.with_capacity(pts.len())
		var $first = Bool.True
		for p in pts {
			if $first {
				$out = $out.append(MoveTo(p.x, p.y))
				$first = Bool.False
			} else {
				$out = $out.append(LineTo(p.x, p.y))
			}
		}
		$out
	}
	MonotoneX => ChartCore.monotone_curve(pts)
	StepBefore => ChartCore.step_curve(pts, Before)
	StepAfter => ChartCore.step_curve(pts, After)
	StepMiddle => ChartCore.step_curve(pts, Middle)
}

quantile_local : List(F64), F64 -> F64
quantile_local = |sorted, q| {
	n = sorted.len()
	if n == 0 {
		return 0.0
	}
	if n == 1 {
		return sorted.get(0) ?? 0.0
	}
	pos = q.max(0.0).min(1.0) * (n - 1).to_f64()
	r = pos.round_to_i64_try() ?? 0
	fl = if (r.to_f64() > pos) r - 1 else r
	lo = fl.max(0).min(n.to_i64_wrap() - 1).to_u64_wrap()
	hi = (lo + 1).min(n - 1)
	frac = pos - lo.to_f64()
	a = sorted.get(lo) ?? 0.0
	b = sorted.get(hi) ?? a
	a + (b - a) * frac
}

repeat_f64_local : F64, U64 -> List(F64)
repeat_f64_local = |val, count| {
	var $out = List.with_capacity(count)
	var $i = 0.U64
	while $i < count {
		$out = $out.append(val)
		$i = $i + 1
	}
	$out
}

list_set_f64_local : List(F64), U64, F64 -> List(F64)
list_set_f64_local = |items, target_idx, val|
	items.map_with_index(|cur, i| if (i == target_idx) val else cur)

# ---------------------------------------------------------------------------
# Expect tests

## All 5 micro-charts mount cleanly with valid and empty/single-point inputs.
expect {
	bytes = Program.mounts(
		Signals.program(
			|| SignalsUi.vstack(
				{},
				[
					Charts.sparkline({ values: Signals.const([10.0, 14.0, 12.0, 18.0, 22.0]), curve: MonotoneX, reference_value: Ref(15.0) }),
					Charts.sparkline({ values: Signals.const([]), area_fill: Bool.False }),
					Charts.sparkline({ values: Signals.const([42.0]) }),
					Charts.spark_bar({ values: Signals.const([3.0, 7.0, 2.0, 9.0]), highlight_max: Bool.True }),
					Charts.bullet_chart({ value: Signals.const(72.0), target: Signals.const(85.0), ranges: [50.0, 80.0, 100.0], label: Signals.const("Revenue target") }),
					Charts.mini_histogram({ values: Signals.const([1.0, 2.0, 2.5, 3.0, 5.0, 8.0, 9.0]), bins: 5 }),
					Charts.win_loss_bars({ values: Signals.const([1.0, -2.0, 3.0, 0.0, -1.0]) }),
				],
			),
		),
	)
	bytes > 0
}

## All 12 core charts mount cleanly via Signals.mounts with realistic data.
expect {
	t0 = Format.unix_ms_from_utc(Format.CivilDateTime.{ year: 2026, month: 1, day: 1, hour: 0, minute: 0, second: 0, millisecond: 0 })
	t1 = t0 + 86_400_000 * 5
	t2 = t0 + 86_400_000 * 10
	pts = [
		ChartCore.Point2.{ x: 0.0, y: 10.0 },
		ChartCore.Point2.{ x: 1.0, y: 24.0 },
		ChartCore.Point2.{ x: 2.0, y: 18.0 },
		ChartCore.Point2.{ x: 3.0, y: 35.0 },
	]
	bytes = Program.mounts(
		Signals.program(
			|| SignalsUi.vstack(
				{},
				[
					Charts.line_chart({
						series: Signals.const([Charts.LineSeries.{ key: "rev", label: "Revenue", points: pts }]),
						description: Described({ label: Signals.const("Revenue trend") }),
						curve: MonotoneX,
						reference_lines: [Charts.ReferenceLine.{ axis: YRef, value: 20.0, label: "Target" }],
						reference_bands: [Charts.ReferenceBand.{ axis: YBand, from: 15.0, to: 25.0 }],
					}),
					Charts.area_chart({
						series: Signals.const([Charts.LineSeries.{ key: "a", label: "A", points: pts }]),
						description: Described({ label: Signals.const("Stacked area") }),
						stack: StackedArea,
					}),
					Charts.bar_chart({
						categories: Signals.const(["Q1", "Q2", "Q3"]),
						series: Signals.const([Charts.BarSeries.{ key: "s1", label: "2026", values: [12.0, 19.0, 27.0] }]),
						description: Described({ label: Signals.const("Quarterly revenue") }),
						show_value_labels: Bool.True,
					}),
					Charts.histogram({
						values: Signals.const([1.0, 2.0, 2.5, 3.0, 4.0, 5.0, 7.0, 8.0, 10.0]),
						description: Described({ label: Signals.const("Latency distribution") }),
						show_mean_line: Bool.True,
					}),
					Charts.scatter_plot({
						series: Signals.const([
							Charts.ScatterSeries.{
								key: "g1",
								label: "Group 1",
								points: [Charts.ScatterPoint.{ x: 1.0, y: 2.0 }, Charts.ScatterPoint.{ x: 3.0, y: 6.0 }],
							},
						]),
						description: Described({ label: Signals.const("Correlation") }),
						show_trendline: Bool.True,
					}),
					Charts.bubble_chart({
						series: Signals.const([
							Charts.ScatterSeries.{
								key: "b1",
								label: "Regions",
								points: [Charts.ScatterPoint.{ x: 1.0, y: 4.0, size: 10.0, label: "East" }, Charts.ScatterPoint.{ x: 2.0, y: 7.0, size: 40.0, label: "West" }],
							},
						]),
						description: Described({ label: Signals.const("Regional bubbles") }),
						show_point_labels: Bool.True,
					}),
					Charts.donut_chart({
						slices: Signals.const([Charts.PieSlice.{ key: "a", label: "Direct", value: 60.0 }, Charts.PieSlice.{ key: "b", label: "Partner", value: 40.0 }]),
						description: Described({ label: Signals.const("Channel mix") }),
						center_kpi: CenterKpi({ value: Signals.const("$4.2M"), caption: Signals.const("Total") }),
					}),
					Charts.pie_chart({
						slices: Signals.const([Charts.PieSlice.{ key: "a", label: "A", value: 30.0 }, Charts.PieSlice.{ key: "b", label: "B", value: 70.0 }]),
						description: Described({ label: Signals.const("Share") }),
					}),
					Charts.heatmap_matrix({
						x_labels: Signals.const(["Mon", "Tue"]),
						y_labels: Signals.const(["AM", "PM"]),
						cells: Signals.const([[10.0, 25.0], [5.0, 40.0]]),
						description: Described({ label: Signals.const("Activity heatmap") }),
					}),
					Charts.waterfall_chart({
						steps: Signals.const([
							Charts.WaterfallStep.{ label: "Start", kind: Delta(100.0) },
							Charts.WaterfallStep.{ label: "Churn", kind: Delta(-15.0) },
							Charts.WaterfallStep.{ label: "Net", kind: Total },
						]),
						description: Described({ label: Signals.const("ARR bridge") }),
					}),
					Charts.box_plot({
						groups: Signals.const([Charts.BoxGroup.{ label: "API", values: [10.0, 12.0, 14.0, 15.0, 18.0, 42.0] }]),
						description: Described({ label: Signals.const("Latency boxplot") }),
					}),
					Charts.gantt_timeline({
						tasks: Signals.const([
							Charts.GanttTask.{ id: 1, label: "Design", start_ms: t0, end_ms: t1, progress: 1.0 },
							Charts.GanttTask.{ id: 2, label: "Build", start_ms: t1, end_ms: t2, progress: 0.5, group: 1 },
							Charts.GanttTask.{ id: 3, label: "Ship", start_ms: t2, end_ms: t2, milestone: Bool.True },
						]),
						dependencies: [Charts.GanttDependency.{ from_id: 1, to_id: 2 }],
						description: Described({ label: Signals.const("Release plan") }),
					}),
				],
			),
		),
	)
	bytes > 0
}

## Empty datasets, legend, chart_card, and custom_plot mount cleanly without crashing.
expect {
	bytes = Program.mounts(
		Signals.program(
			|| Signals.state(
				ChartCore.SeriesVisibility.all_visible,
				|vis| {
					chart = Charts.line_chart({
						series: Signals.const([]),
						description: Described({ label: Signals.const("Empty line chart") }),
						visibility: vis.signal(),
					})
					leg = Charts.legend({
						items: Signals.const([Charts.LegendItem.{ key: "rev", label: "Revenue", token: "@viz.1" }]),
						visibility: vis.signal(),
						on_toggle: vis.set_value(|v, key| v.toggle(key)),
					})
					card = Charts.chart_card(
						{
							title: Signals.const("Monthly Revenue"),
							subtitle: Signals.const("FY 2026"),
							canvas_reference: "rev-chart",
							legend: Legend(leg),
							data_table: DataTable({
								label: Signals.const("Revenue table"),
								columns: [{ key: "m", heading: "Month", values: Signals.const(["Jan"]) }],
								on_select: vis.set_value(|v, _| v),
							}),
						},
						chart,
					)
					custom = Charts.custom_plot({ description: Described({ label: Signals.const("Custom plot") }) }, [])
					SignalsUi.vstack({}, [card, custom])
				},
			),
		),
	)
	bytes > 0
}

## Pure VectorScene builders emit deterministic standalone SVG markup for line and bar charts.
expect {
	line_svg = ChartCore.emit_svg(
		Charts.line_scene({
			title: "Monthly Revenue",
			series: [
				Charts.LineSeries.{
					key: "rev",
					label: "Revenue",
					points: [ChartCore.Point2.{ x: 0.0, y: 10.0 }, ChartCore.Point2.{ x: 1.0, y: 25.0 }, ChartCore.Point2.{ x: 2.0, y: 18.0 }],
				},
			],
		}),
		{},
	)
	bar_svg = ChartCore.emit_svg(
		Charts.bar_scene({
			title: "Quarterly Sales",
			categories: ["Q1", "Q2"],
			series: [Charts.BarSeries.{ key: "s", label: "2026", values: [120.0, 180.0] }],
		}),
		{},
	)
	line_svg.contains("<svg")
		and line_svg.contains("<title>Monthly Revenue</title>")
		and line_svg.contains("<path d=\"M")
		and bar_svg.contains("<title>Quarterly Sales</title>")
		and bar_svg.contains("<rect ")
}

## Tukey box summary computes exact quartiles and identifies 1.5x IQR outliers.
expect {
	match Charts.compute_box_summary([10.0, 12.0, 13.0, 14.0, 15.0, 16.0, 18.0, 60.0]) {
		Ok(s) =>
			s.count == 8
				and s.median == 14.5
				and s.outliers == [60.0]
				and s.max_whisker == 18.0
		Err(_) => Bool.False
	}
}

## Shared crosshair with CrosshairTooltip mounts crosshair layers and a coordinate-anchored Acrylic tooltip.
expect {
	bytes = Program.mounts(
		Signals.program(
			|| Signals.state(
				ActiveCrosshair(ChartCore.CrosshairPoint.{ x_world: 2.0, y_world: 18.0, x_dip: 240.0, y_dip: 110.0, snapped_x: 2.0, snapped_index: 2 }),
				|xh|
					Charts.line_chart({
						series: Signals.const([
							Charts.LineSeries.{
								key: "rev",
								label: "Revenue",
								points: [ChartCore.Point2.{ x: 0.0, y: 10.0 }, ChartCore.Point2.{ x: 2.0, y: 18.0 }],
							},
						]),
						description: Described({ label: Signals.const("Crosshair chart") }),
						behavior: {
							tooltip: CrosshairTooltip,
							zoom: ZoomX({}),
							brush: ShiftBrushX,
							crosshair: SharedCrosshair({ value: xh.signal(), on_change: xh.set_value(|_, next| next) }),
						},
					}),
			),
		),
	)
	bytes > 0
}

charts_mount_wire_bytes : (() -> Elem(Signals.Root)) -> List(U8)
charts_mount_wire_bytes = |view| {
	(_, commands, _) = (EngineHost.driver(EngineHost.program_raw({ max_inflight: 0 }, |_| view())).init)([])
	commands
}

## Issues #28 & #29: Responsive `Fill` charts observe `Canvas.on_size` (`size` event) and recompute `PlotFrame`, `world`, `layer-clip`, and axes reactively, while `Fixed` charts stay on the static fast path.
expect {
	d_initial = resolve_chart_dims(Fill, Fixed(280), 520.0, 280.0, { width: 0, height: 0 })
	d_resized = resolve_chart_dims(Fill, Fixed(280), 520.0, 280.0, { width: 960, height: 280 })
	d_both_fill = resolve_chart_dims(Fill, Fill, 640.0, 280.0, { width: 800, height: 420 })
	d_fixed = resolve_chart_dims(Fixed(400), Fixed(240), 520.0, 280.0, { width: 960, height: 500 })

	fill_heatmap_wire = charts_mount_wire_bytes(
		|| Charts.heatmap_matrix({
			x_labels: Signals.const(["Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]),
			y_labels: Signals.const(["AM", "PM"]),
			cells: Signals.const([[1.0, 2.0, 3.0, 4.0, 5.0, 6.0], [2.0, 3.0, 4.0, 5.0, 6.0, 7.0]]),
			description: Described({ label: Signals.const("Responsive heatmap") }),
			width: Fill,
			height: Fixed(280),
		}),
	)
	fixed_heatmap_wire = charts_mount_wire_bytes(
		|| Charts.heatmap_matrix({
			x_labels: Signals.const(["Mon", "Tue"]),
			y_labels: Signals.const(["AM", "PM"]),
			cells: Signals.const([[1.0, 2.0], [3.0, 4.0]]),
			description: Described({ label: Signals.const("Static heatmap") }),
			width: Fixed(400),
			height: Fixed(240),
		}),
	)
	fill_line_wire = charts_mount_wire_bytes(
		|| Charts.line_chart({
			series: Signals.const([
				Charts.LineSeries.{
					key: "s1",
					label: "S1",
					points: [ChartCore.Point2.{ x: 0.0, y: 1.0 }, ChartCore.Point2.{ x: 1.0, y: 4.0 }],
				},
			]),
			description: Described({ label: Signals.const("Responsive line") }),
			width: Fill,
			height: Fill,
		}),
	)
	fill_hm_text = Str.from_utf8_lossy(fill_heatmap_wire)
	fixed_hm_text = Str.from_utf8_lossy(fixed_heatmap_wire)
	fill_line_text = Str.from_utf8_lossy(fill_line_wire)
	size_listener = "\u(0004)\u(0000)\u(0000)\u(0000)size"

	fill_bar_wire = charts_mount_wire_bytes(
		|| Charts.bar_chart({
			categories: Signals.const(["A", "B"]),
			series: Signals.const([Charts.BarSeries.{ key: "s", label: "S", values: [1.0, 2.0] }]),
			description: Described({ label: Signals.const("Responsive bar") }),
			width: Fill,
		}),
	)
	fill_hist_wire = charts_mount_wire_bytes(
		|| Charts.histogram({
			values: Signals.const([1.0, 2.0, 3.0, 4.0]),
			description: Described({ label: Signals.const("Responsive hist") }),
			width: Fill,
		}),
	)
	fill_scatter_wire = charts_mount_wire_bytes(
		|| Charts.scatter_plot({
			series: Signals.const([
				Charts.ScatterSeries.{ key: "g", label: "G", points: [Charts.ScatterPoint.{ x: 1.0, y: 2.0 }] },
			]),
			description: Described({ label: Signals.const("Responsive scatter") }),
			width: Fill,
		}),
	)
	fill_area_wire = charts_mount_wire_bytes(
		|| Charts.area_chart({
			series: Signals.const([
				Charts.LineSeries.{ key: "a", label: "A", points: [ChartCore.Point2.{ x: 0.0, y: 1.0 }, ChartCore.Point2.{ x: 1.0, y: 2.0 }] },
			]),
			description: Described({ label: Signals.const("Responsive area") }),
			width: Fill,
		}),
	)
	fill_spark_wire = charts_mount_wire_bytes(
		|| Charts.sparkline({
			values: Signals.const([1.0, 3.0, 2.0]),
			width: Fill,
		}),
	)
	fixed_spark_wire = charts_mount_wire_bytes(
		|| Charts.sparkline({
			values: Signals.const([1.0, 3.0, 2.0]),
			width: Fixed(96),
		}),
	)

	d_initial == { width: 520.0, height: 280.0 }
		and d_resized == { width: 960.0, height: 280.0 }
		and d_both_fill == { width: 800.0, height: 420.0 }
		and d_fixed == { width: 400.0, height: 240.0 }
		and needs_responsive_size(Fill, Fixed(280))
		and needs_responsive_size(Fixed(400), Fill)
		and !needs_responsive_size(Fixed(400), Fixed(280))
		and fill_hm_text.contains(size_listener)
		and !fixed_hm_text.contains(size_listener)
		and fill_line_text.contains(size_listener)
		and Str.from_utf8_lossy(fill_bar_wire).contains(size_listener)
		and Str.from_utf8_lossy(fill_hist_wire).contains(size_listener)
		and Str.from_utf8_lossy(fill_scatter_wire).contains(size_listener)
		and Str.from_utf8_lossy(fill_area_wire).contains(size_listener)
		and Str.from_utf8_lossy(fill_spark_wire).contains(size_listener)
		and !Str.from_utf8_lossy(fixed_spark_wire).contains(size_listener)
}

## Hidden series and invalid scatter coordinates do not shift keys.
expect {
	bars = [Charts.BarSeries.{ key: "actual", label: "Actual", values: [-32] }, Charts.BarSeries.{ key: "plan", label: "Plan", values: [30] }]
	vis = ChartCore.SeriesVisibility.{ hidden: Set.from_list(["actual"]) }
	points = [Charts.ScatterSeries.{ key: "plan", label: "Plan", points: [{ x: 0, y: 0.0.F64 / 0.0 }, { x: 3, y: 4 }], point_keys: ["absent", "present"] }]
	bar_picks(["Freight"], ["freight"], bars, vis) == [Part({ key: "freight", series: "plan", part: "bar" })] and scatter_picks(points, vis) == [Part({ key: "present", series: "plan", part: "point" })]
}

## A display-only chart must not construct a semantic index for constant input.
expect {
	wire = charts_mount_wire_bytes(|| mount_chart_canvas_s(Signals.const(ChartCore.PlotFrame.compute({ width: 480, height: 240 })), NoHandler, Fixed(480), Fixed(240), Decorative, {}, [], [], [], || crash "unsubscribed chart built a pick table"))
	!wire.is_empty() and !Str.from_utf8_lossy(wire).contains("mark-click")
}

## The activation handler enables one native ID column and subscribes only to clicks.
expect {
	wire = charts_mount_wire_bytes(|| Signals.state(Cleared, |picked| Charts.bar_chart({ categories: Signals.const(["Freight"]), category_keys: Signals.const(["freight"]), series: Signals.const([Charts.BarSeries.{ key: "actual", label: "Actual", values: [-32] }]), description: Described({ label: Signals.const("Spend") }), orientation: HorizontalBars, behavior: { revision: Signals.const(37), on_select_mark: Handle(picked.set_value(|old, result| result ?? old)) } })))
	markup = Str.from_utf8_lossy(wire)
	markup.contains("layer-ids") and markup.contains("mark-click") and !markup.contains("mark-enter")
}

## Horizontal signed bars preserve keys, absolute values and a shared zero.
expect {
	props = Charts.BarSceneProps.{ title: "Profit impact", categories: ["Air freight and regional contracts", "Air freight and regional contracts"], category_keys: ["prior", "latest"], orientation: HorizontalBars, revision: 9, series: [{ key: "plan", label: "Plan", values: [-32.125, 9] }, { key: "budget", label: "Budget", values: [14, -20] }] }
	ready = Charts.bar_plan(props) ?? crash "valid financial inputs"
	hidden = Charts.bar_plan({ ..props, visibility: { hidden: Set.from_list(["budget"]) } }) ?? crash "valid filtered inputs"
	bars = ready.marks.keep_if(|m| m.part == "bar")
	scene = Charts.bar_scene(props)
	svg = ChartCore.emit_svg(scene, { output_scale: 2 })
	cases = match bars {
		[a, b, c, d] => match (a.shape, b.shape, c.shape, d.shape) {
			(Box(left), Box(right), Box(next), Box(last)) => left.x < right.x and (left.x + left.w - right.x).abs() < 0.01 and left.y < right.y and right.y < next.y and next.y < last.y
			_ => Bool.False
		}
		_ => Bool.False
	}
	cases and Viz.layout(ready).issues.is_empty()
		and bars.map(|m| (m.key, m.series)) == [("prior", "plan"), ("prior", "budget"), ("latest", "plan"), ("latest", "budget")]
		and ready.revision == 9 and hidden.columns == ["Plan"] and !hidden.marks.any(|m| m.series == "budget")
		and svg.contains("width=\"1280\" height=\"560\" viewBox=\"0 0 640 280\"")
		and svg.contains("clipPath") and svg.contains("…")
		and svg.contains("<row key=\"prior\" label=\"Air freight and regional contracts\"><cell>-32.125</cell>")
}

## Invalid category counts, ambiguous keys and zero percentage bases are caught before layout.
expect {
	p = Charts.BarSceneProps.{ title: "Units", categories: ["One", "Two"], series: [{ key: "a", label: "A", values: [1, 0] }] }
	Charts.bar_plan({ ..p, category_keys: ["a"] }) == Err(InvalidCount("categories"))
		and Charts.bar_plan({ ..p, category_keys: ["a", "a"] }) == Err(DuplicateKey("a"))
		and Charts.bar_plan({ ..p, layout: NormalizedBars }) == Err(InvalidBase("Two"))
}

## Visible series retain the same colour when another series is hidden.
expect {
	p = Charts.BarSceneProps.{ title: "Budget", categories: ["Operating costs"], series: [{ key: "a", label: "First bid", values: [-2] }, { key: "b", label: "Revised", values: [-1] }] }
	full = Charts.bar_plan(p) ?? crash "valid budget"
	filtered = Charts.bar_plan({ ..p, visibility: { hidden: Set.from_list(["a"]) } }) ?? crash "valid filter"
	full.marks.find_first(|m| m.series == "b").map_ok(|m| m.token) == filtered.marks.find_first(|m| m.series == "b").map_ok(|m| m.token)
}

## An invalid data refresh cannot leave a fabricated zero or a stale pick.
expect {
	frame = bar_frame(500, 250, HorizontalBars, Bool.False, Bool.False)
	series = [Charts.BarSeries.{ key: "s", label: "Sales", values: [0] }]
	prepare = |cats| compute_bar_chart(cats, cats, series, ChartCore.SeriesVisibility.all_visible, frame, HorizontalBars, NormalizedBars)
	prepare(["x", "y"]) == Err(InvalidCount("s")) and prepare(["x"]) == Err(InvalidBase("x"))
}

## Charts.tea_view renders a pure Charts.bar_plan inside a TEA program via Viz.island.
expect {
	plan = Charts.bar_plan({
		title: "Units",
		categories: ["North", "South"],
		series: [{ key: "rev", label: "Revenue", values: [12.0, 18.0] }],
	}) ?? crash "valid chart plan"
	init_pick : Viz.Pick
	init_pick = Cleared
	prog = Tea.program({
		init: || (init_pick, Tea.none()),
		update: |_, next| (next, Tea.none()),
		view: |picked| Charts.tea_view(plan, { selection: Controlled({ value: picked, on_change: |p| p }) }),
	})
	Program.mounts(prog) > 0
}
