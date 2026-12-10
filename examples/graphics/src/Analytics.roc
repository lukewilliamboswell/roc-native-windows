import pf.Canvas
import pf.Charts
import pf.Format

## Deterministic analytical datasets and pure SVG builder for the "Analytics"
## showcase tab exercising `Charts` (`line_chart`, `area_chart`, `bar_chart`,
## `histogram`, `scatter_plot`, `heatmap_matrix`, `legend`, `chart_card`) and
## `Format` (`compact`, `number`, `integer`, `percent`).
Analytics := [].{

	## Month labels for the quarterly telemetry table twin.
	months : List(Str)
	months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

	## Three telemetry series plotted in `Charts.line_chart` with interactive legend toggle.
	line_series : List(Charts.LineSeries)
	line_series = [
		Charts.LineSeries.{
			key: "requests",
			label: "Requests (k/s)",
			points: to_points([124.0, 138.0, 152.0, 147.0, 169.0, 184.0, 196.0, 191.0, 214.0, 228.0, 241.0, 256.0]),
			token: "@viz.5",
			show_points: Bool.True,
		},
		Charts.LineSeries.{
			key: "cache_hits",
			label: "Cache hits (k/s)",
			points: to_points([96.0, 108.0, 121.0, 118.0, 139.0, 153.0, 165.0, 162.0, 182.0, 195.0, 209.0, 224.0]),
			token: "@viz.3",
			dash: [6.0, 3.0],
		},
		Charts.LineSeries.{
			key: "queue_depth",
			label: "Queue depth",
			points: to_points([28.0, 31.0, 34.0, 29.0, 33.0, 38.0, 41.0, 36.0, 39.0, 42.0, 40.0, 37.0]),
			token: "@viz.1",
			dash: [2.0, 2.0],
		},
	]

	## Interactive legend items matching `line_series`.
	line_legend_items : List(Charts.LegendItem)
	line_legend_items = [
		Charts.LegendItem.{ key: "requests", label: "Requests (k/s)", token: "@viz.5", marker: CircleMarker },
		Charts.LegendItem.{ key: "cache_hits", label: "Cache hits (k/s)", token: "@viz.3", marker: SquareMarker, dash: [6.0, 3.0] },
		Charts.LegendItem.{ key: "queue_depth", label: "Queue depth", token: "@viz.1", marker: DiamondMarker, dash: [2.0, 2.0] },
	]

	## Formatted monthly request counts for the toggleable `Canvas.data_table` inside `chart_card`.
	line_table_requests : List(Str)
	line_table_requests = [124_000.0, 138_000.0, 152_000.0, 147_000.0, 169_000.0, 184_000.0, 196_000.0, 191_000.0, 214_000.0, 228_000.0, 241_000.0, 256_000.0].map(
		|v| Format.compact(v, {}),
	)

	## Formatted monthly cache hit ratios for the toggleable `Canvas.data_table`.
	line_table_hit_rate : List(Str)
	line_table_hit_rate = [0.774, 0.783, 0.796, 0.803, 0.822, 0.832, 0.842, 0.848, 0.850, 0.855, 0.867, 0.875].map(
		|r| Format.percent(r, { decimals: 1 }),
	)

	## Stacked capacity utilization series for `Charts.area_chart`.
	area_series : List(Charts.LineSeries)
	area_series = [
		Charts.LineSeries.{
			key: "compute",
			label: "Compute",
			points: to_points([32.0, 36.0, 39.0, 41.0, 44.0, 48.0, 52.0, 50.0]),
			token: "@viz.5",
		},
		Charts.LineSeries.{
			key: "storage",
			label: "Storage",
			points: to_points([18.0, 19.0, 21.0, 23.0, 24.0, 25.0, 27.0, 28.0]),
			token: "@viz.3",
		},
		Charts.LineSeries.{
			key: "network",
			label: "Network",
			points: to_points([10.0, 12.0, 14.0, 13.0, 15.0, 17.0, 18.0, 19.0]),
			token: "@viz.2",
		},
	]

	## Regional throughput comparison for `Charts.bar_chart`.
	bar_categories : List(Str)
	bar_categories = ["North", "East", "South", "West"]

	bar_series : List(Charts.BarSeries)
	bar_series = [
		Charts.BarSeries.{ key: "target", label: "Target", values: [72.0, 88.0, 65.0, 94.0], token: "@viz.2" },
		Charts.BarSeries.{ key: "actual", label: "Actual", values: [78.0, 84.0, 71.0, 102.0], token: "@viz.5" },
	]

	## Deterministic latency distribution (ms) for `Charts.histogram`.
	histogram_values : List(F64)
	histogram_values = generate_latencies(64)

	## Two service clusters for `Charts.scatter_plot` (throughput vs p95 latency).
	scatter_series : List(Charts.ScatterSeries)
	scatter_series = [
		Charts.ScatterSeries.{
			key: "edge",
			label: "Edge nodes",
			points: generate_scatter(16, 18.0, 0.35, 11),
			token: "@viz.5",
			marker: FixedMarker(CircleMarker),
		},
		Charts.ScatterSeries.{
			key: "core",
			label: "Core nodes",
			points: generate_scatter(16, 26.0, 0.42, 37),
			token: "@viz.6",
			marker: FixedMarker(DiamondMarker),
		},
	]

	## Weekday × time-bucket load matrix for `Charts.heatmap_matrix`.
	heatmap_x_labels : List(Str)
	heatmap_x_labels = ["00h", "04h", "08h", "12h", "16h", "20h"]

	heatmap_y_labels : List(Str)
	heatmap_y_labels = ["Mon", "Tue", "Wed", "Thu", "Fri"]

	heatmap_cells : List(List(F64))
	heatmap_cells = [
		[18.0, 14.0, 54.0, 82.0, 76.0, 42.0],
		[16.0, 12.0, 61.0, 88.0, 84.0, 46.0],
		[19.0, 15.0, 64.0, 93.0, 89.0, 51.0],
		[17.0, 13.0, 59.0, 86.0, 81.0, 48.0],
		[20.0, 16.0, 52.0, 79.0, 68.0, 35.0],
	]

	## Pure-Roc `VectorScene` for exporting the visible `line_series` via `Charts.Core.emit_svg`.
	line_vector_scene : Charts.Core.SeriesVisibility -> Charts.Core.VectorScene
	line_vector_scene = |vis| {
		w = 640.0.F32
		h = 260.0.F32
		palette = Canvas.data_viz(Light)
		visible = Analytics.line_series.keep_if(|s| vis.is_visible(s.key))
		var $items = []
		var $idx = 0.U64
		for s in visible {
			pts = s.points.map(
				|p| {
					x = 48.0 + (p.x.to_f32_wrap() / 11.0) * (w - 72.0)
					y = (h - 36.0) - (p.y.to_f32_wrap() / 270.0) * (h - 60.0)
					{ x, y }
				},
			)
			$items = $items.append(
				VPolyline({
					points: pts,
					paint: {
						stroke: SolidStroke({
							color: Canvas.data_viz_hue(palette, $idx),
							width: 2.0,
							dash: s.dash,
							join: Round,
						}),
					},
				}),
			)
			$idx = $idx + 1
		}
		Charts.Core.VectorScene.{
			width: w,
			height: h,
			title: "Quarterly telemetry",
			description: "Monthly request volume, cache hits, and queue depth",
			background: SolidBg(Canvas.rgb(0xFF, 0xFF, 0xFF)),
			items: $items,
		}
	}
}

to_points : List(F64) -> List(Charts.Core.Point2)
to_points = |vals| vals.map_with_index(|y, idx| Charts.Core.Point2.{ x: idx.to_f64(), y })

generate_latencies : U64 -> List(F64)
generate_latencies = |count| {
	var $out = List.with_capacity(count)
	var $seed = 98_765.U64
	for _ in (0.U64).until(count) {
		$seed = ($seed * 1_103_515_245 + 12_345) % 2_147_483_648
		u1 = $seed.to_f64() / 2_147_483_648.0
		$seed = ($seed * 1_103_515_245 + 12_345) % 2_147_483_648
		u2 = $seed.to_f64() / 2_147_483_648.0
		# Approximate bell-shaped latency distribution centered near 28 ms.
		ms = 12.0 + (u1 + u2) * 16.0
		$out = $out.append(ms)
	}
	$out
}

generate_scatter : U64, F64, F64, U64 -> List(Charts.ScatterPoint)
generate_scatter = |count, base_y, slope, salt| {
	var $out = List.with_capacity(count)
	var $seed = 4_242 + salt * 997
	for i in (0.U64).until(count) {
		$seed = ($seed * 1_103_515_245 + 12_345) % 2_147_483_648
		jitter = ($seed.to_f64() / 2_147_483_648.0 - 0.5) * 8.0
		x = 10.0 + i.to_f64() * 5.5
		y = base_y + x * slope + jitter
		$out = $out.append(Charts.ScatterPoint.{ x, y })
	}
	$out
}

## Analytics datasets are non-empty, well-formed, and emit valid SVG via `Charts.Core.emit_svg`.
expect {
	svg = Charts.Core.emit_svg(Analytics.line_vector_scene(Charts.Core.SeriesVisibility.all_visible), {})
	Analytics.line_series.len() == 3
		and Analytics.area_series.len() == 3
		and Analytics.bar_series.len() == 2
		and Analytics.histogram_values.len() == 64
		and Analytics.scatter_series.len() == 2
		and Analytics.heatmap_cells.len() == 5
		and svg.contains("<svg ")
		and svg.contains("Quarterly telemetry")
}
