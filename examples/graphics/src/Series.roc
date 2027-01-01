import pf.Canvas
import pf.Charts
import pf.Format

## A long deterministic time series and the pure work that draws it: min-max
## decimation of the visible samples to the chart's width, axis ticks for the
## visible range, crosshair snapping, SVG export, and the sparkline's window
## over the whole series.
##
## The chart's world is its own box in DIPs, so a viewport maps world `x` to
## the screen as `x * scale + tx` whatever its fit.
Series := [].{

	## Samples in the series.
	count : U64
	count = 12_000

	## The chart's size in DIPs, which is also its world.
	chart_width : F32
	chart_width = 720.0

	chart_height : F32
	chart_height = 260.0

	## The sparkline's size in DIPs, which is also its world.
	spark_height : F32
	spark_height = 48.0

	## Values run from 0 to this, bottom to top.
	value_max : F32
	value_max = 120.0

	## Nominal mean baseline used to compute crosshair deltas.
	baseline : F64
	baseline = 52.0

	## Height of the axis gutter at the top of the chart.
	axis_height : F32
	axis_height = 26.0

	## Width of the Y-axis gutter on the left of the chart.
	plot_left : F32
	plot_left = 36.0

	## Points the decimated line keeps per DIP of width: a bucket's minimum
	## and maximum.
	buckets : U64
	buckets = 360

	## The samples: two slow waves, a fast ripple, a fixed pseudo-random
	## jitter and a spike every 2,333 samples, which decimation must keep.
	samples : List(F32)
	samples = generate(Series.count)

	## Points of a polyline in chart world units.
	Polyline : { x : List(F32), y : List(F32) }

	## Plot frame covering the clipped sensor area below the top axis gutter
	## and to the right of the left Y-axis gutter, scaled to `canvas_w` DIPs.
	plot_frame_for : F32 -> Charts.Core.PlotFrame
	plot_frame_for = |canvas_w| {
		width = canvas_w.max(Series.plot_left + 1.0)
		left = Series.plot_left * width / Series.chart_width
		Charts.Core.PlotFrame.{
			width,
			height: Series.chart_height,
			margins: Charts.Core.Margins.{ top: Series.axis_height, right: 0.0, bottom: 0.0, left },
			plot: Charts.Core.PlotRect.{ x: left, y: Series.axis_height, w: width - left, h: Series.chart_height - Series.axis_height },
		}
	}

	## Plot frame covering the clipped sensor area below the top axis gutter.
	plot_frame : Charts.Core.PlotFrame
	plot_frame = Series.plot_frame_for(Series.chart_width)

	## First and last visible sample at viewport (`tx`, `scale`).
	visible_range : F32, F32 -> { first : U64, last : U64 }
	visible_range = |tx, scale| {
		s = scale.max(0.000_001)
		lo = (Series.plot_left - tx) / s
		hi = (Series.chart_width - tx) / s
		{ first: sample_at(lo), last: sample_at(hi) }
	}

	## Visible sample range padded by ±50% on both sides (clamped to the series)
	## with bucket budget scaled to preserve visible resolution during live panning.
	overscan_range : F32, F32 -> { first : U64, last : U64, buckets : U64 }
	overscan_range = |tx, scale| {
		visible = Series.visible_range(tx, scale)
		span = visible.last - visible.first + 1
		pad = span // 2
		first = if (visible.first > pad) visible.first - pad else 0
		last = (visible.last + pad).min(Series.count - 1)
		padded_span = last - first + 1
		bucket_count = (Series.buckets * padded_span // span.max(1)).max(Series.buckets).min(Series.buckets * 2)
		{ first, last, buckets: bucket_count }
	}

	## Reference Y-axis ticks and screen Y coordinates across the plot headroom.
	y_ticks : List({ value : I64, y : F32 })
	y_ticks = [30.I64, 60.I64, 90.I64, 120.I64].map(|value| { value, y: world_y(value.to_f32()) })

	## Min-max decimation of the samples from `first` to `last` into at most
	## two points per bucket, kept in sample order so peaks and troughs
	## survive at any zoom. Short ranges keep every sample.
	decimate : List(F32), U64, U64, U64 -> Polyline
	decimate = |values, first, last, bucket_count| {
		end = last.min(values.len().max(1) - 1)
		start = first.min(end)
		span = end - start + 1
		if span <= bucket_count * 2 {
			var $xs = []
			var $ys = []
			for index in start.until(end + 1) {
				$xs = $xs.append(world_x(index))
				$ys = $ys.append(world_y(values.get(index) ?? 0.0))
			}
			return { x: $xs, y: $ys }
		}
		var $xs = []
		var $ys = []
		for bucket in (0.U64).until(bucket_count) {
			from = start + span * bucket // bucket_count
			to = start + span * (bucket + 1) // bucket_count
			var $min_at = from
			var $max_at = from
			var $min = F32.highest
			var $max = F32.lowest
			for index in from.until(to) {
				value = values.get(index) ?? 0.0
				if value < $min {
					$min = value
					$min_at = index
				}
				if value > $max {
					$max = value
					$max_at = index
				}
			}
			(a, b) = if ($min_at <= $max_at) ($min_at, $max_at) else ($max_at, $min_at)
			$xs = $xs.append(world_x(a))
			$ys = $ys.append(world_y(values.get(a) ?? 0.0))
			if a != b {
				$xs = $xs.append(world_x(b))
				$ys = $ys.append(world_y(values.get(b) ?? 0.0))
			}
		}
		{ x: $xs, y: $ys }
	}

	## The whole series decimated to the sparkline's width.
	sparkline : List(F32) -> Polyline
	sparkline = |values| {
		line = Series.decimate(values, 0, values.len() - 1, 180)
		{ x: line.x, y: line.y.map(|y| y * Series.spark_height / Series.chart_height) }
	}

	## Axis ticks for the visible samples: a sample number and where it sits
	## on screen, at the coarsest step that leaves room between labels.
	ticks : F32, F32 -> List({ sample : U64, screen_x : F32 })
	ticks = |tx, scale| {
		{ first, last } = Series.visible_range(tx, scale)
		span = last - first
		step = [100, 200, 500, 1000, 2000, 5000].find_first(|s| span // s <= 6) ?? 5000
		var $ticks = []
		var $sample = (first + step - 1) // step * step
		while $sample <= last {
			$ticks = $ticks.append({ sample: $sample, screen_x: world_x($sample) * scale + tx })
			$sample = $sample + step
		}
		$ticks
	}

	## The visible window drawn over the sparkline: its left edge and width
	## in sparkline world coordinates.
	window : F32, F32 -> { x : F32, w : F32 }
	window = |tx, scale| {
		s = scale.max(0.000_001)
		lo = ((Series.plot_left - tx) / s).max(Series.plot_left)
		hi = ((Series.chart_width - tx) / s).min(Series.chart_width)
		{ x: lo, w: (hi - lo).max(2.0) }
	}

	## Snap a screen-space pointer X (DIPs) to the nearest sample and build a
	## `Charts.Core.CrosshairPoint` for screen-space crosshair & Acrylic tooltip.
	crosshair_at : F32, Canvas.Viewport -> Charts.Core.CrosshairPoint
	crosshair_at = |x_dip, viewport| {
		s = viewport.scale_x.max(0.000_001)
		x_world = ((x_dip - viewport.tx) / s).max(Series.plot_left).min(Series.chart_width)
		index = sample_at(x_world)
		value = Series.samples.get(index) ?? 0.0
		snapped_wx = world_x(index)
		snapped_wy = world_y(value)
		snapped_dx = (snapped_wx * s + viewport.tx).max(Series.plot_left).min(Series.chart_width)
		snapped_dy = (snapped_wy * viewport.scale_y + viewport.ty).max(Series.axis_height).min(Series.chart_height)
		Charts.Core.CrosshairPoint.{
			x_world: snapped_wx.to_f64(),
			y_world: value.to_f64(),
			x_dip: snapped_dx,
			y_dip: snapped_dy,
			snapped_x: index.to_f64(),
			snapped_index: index,
		}
	}

	## Snap a screen-space pointer X (DIPs) on a responsively sized canvas of
	## width `canvas_w` to the nearest sample.
	crosshair_at_width : F32, F32, Canvas.Viewport -> Charts.Core.CrosshairPoint
	crosshair_at_width = |x_dip, canvas_w, viewport| {
		scale_dip = (canvas_w / Series.chart_width).max(0.000_001)
		pt = Series.crosshair_at(x_dip / scale_dip, viewport)
		Charts.Core.CrosshairPoint.{
			x_world: pt.x_world,
			y_world: pt.y_world,
			x_dip: pt.x_dip * scale_dip,
			y_dip: pt.y_dip,
			snapped_x: pt.snapped_x,
			snapped_index: pt.snapped_index,
		}
	}

	## Format a crosshair readout using `Format` (sample index, sensor value, and delta).
	format_crosshair : Charts.Core.CrosshairPoint -> Str
	format_crosshair = |pt| {
		idx_str = Format.integer(pt.snapped_index.to_i64_wrap(), {})
		val_str = Format.number(pt.y_world, { min_decimals: 1, max_decimals: 1 })
		delta_str = Format.delta(pt.y_world - Series.baseline, { kind: DeltaNumber, decimals: 1 })
		"Sample #${idx_str} · ${val_str} (${delta_str})"
	}

	## Build a deterministic pure-Roc `VectorScene` for SVG export via `Charts.Core.emit_svg`.
	vector_scene : Canvas.Viewport -> Charts.Core.VectorScene
	vector_scene = |viewport| {
		range = Series.visible_range(viewport.tx, viewport.scale_x)
		line = Series.decimate(Series.samples, range.first, range.last, Series.buckets)
		tick_list = Series.ticks(viewport.tx, viewport.scale_x)
		palette = Canvas.data_viz(Light)
		scale_x = viewport.scale_x.max(0.000_001)
		var $pts = List.with_capacity(line.x.len())
		var $i = 0.U64
		while $i < line.x.len() {
			wx = line.x.get($i) ?? 0.0
			wy = line.y.get($i) ?? 0.0
			$pts = $pts.append({ x: wx * scale_x + viewport.tx, y: wy })
			$i = $i + 1
		}
		tick_items : List(Charts.Core.VectorItem)
		tick_items = tick_list.map(
			|t| VText(
				Charts.Core.VTextProps.{
					x: t.screen_x + 4.0,
					y: Series.axis_height * 0.55,
					text: Format.integer(t.sample.to_i64_wrap(), {}),
					font_family: "Segoe UI",
					font_size: 11.0,
					color: Canvas.rgb(0x5B, 0x63, 0x70),
					anchor: Left,
				},
			),
		)
		base_items : List(Charts.Core.VectorItem)
		base_items = [
			VClipGroup({
				clip: Series.plot_frame.plot,
				children: [
					VRect(
						Charts.Core.VRectProps.{
							x: Series.plot_left,
							y: 120.0,
							w: Series.chart_width - Series.plot_left,
							h: 50.0,
							paint: Charts.Core.VectorPaint.{ fill: SolidFill(Canvas.rgba(0x00, 0x9A, 0x70, 0x28)) },
						},
					),
					VPolyline({
						points: $pts,
						paint: Charts.Core.VectorPaint.{
							stroke: SolidStroke(
								Charts.Core.VectorStroke.{
									color: palette.categorical_5,
									width: 1.5,
									join: Round,
								},
							),
						},
					}),
				],
			}),
			VPolyline({
				points: [{ x: Series.plot_left, y: Series.axis_height }, { x: Series.chart_width, y: Series.axis_height }],
				paint: Charts.Core.VectorPaint.{
					stroke: SolidStroke(Charts.Core.VectorStroke.{ color: Canvas.rgb(0x88, 0x92, 0xA0), width: 1.0 }),
				},
			}),
		]
		Charts.Core.VectorScene.{
			width: Series.chart_width,
			height: Series.chart_height,
			title: "Sensor readings",
			description: "12,000 sensor samples (visible ${range.first.to_str()} to ${range.last.to_str()})",
			background: SolidBg(Canvas.rgb(0xFF, 0xFF, 0xFF)),
			items: base_items.concat(tick_items),
		}
	}
}

## World `x` of sample `index`, mapped into `[Series.plot_left, Series.chart_width]`.
world_x : U64 -> F32
world_x = |index| Series.plot_left + index.to_f32() * (Series.chart_width - Series.plot_left) / Series.count.to_f32()

## World `y` of a value: the top of the plot is just below the axis gutter.
world_y : F32 -> F32
world_y = |value| {
	top = Series.axis_height + 8.0
	bottom = Series.chart_height - 8.0
	bottom - value.max(0.0).min(Series.value_max) * (bottom - top) / Series.value_max
}

## The sample at world `x`, clamped to the series.
sample_at : F32 -> U64
sample_at = |x| {
	raw = ((x - Series.plot_left) * Series.count.to_f32() / (Series.chart_width - Series.plot_left)).to_f64()
	if raw <= 0.0 {
		0
	} else {
		index = raw.round_to_i64_try() ?? 0
		index.to_u64_wrap().min(Series.count - 1)
	}
}

generate : U64 -> List(F32)
generate = |n| {
	var $values = List.with_capacity(n)
	var $seed = 2_463_534_242.U64
	for index in (0.U64).until(n) {
		t = index.to_f32()
		# A 31-bit linear congruential generator: the same jitter every run.
		$seed = ($seed * 1_103_515_245 + 12_345) % 2_147_483_648
		jitter = ($seed.to_f32() / 2_147_483_648.0 - 0.5) * 6.0
		spike = if (index % 2_333 == 1_200) 28.0 else 0.0
		value = 52.0 + 18.0 * (t / 700.0).sin() + 7.0 * (t / 95.0).sin() + 3.0 * (t / 13.0).sin() + jitter + spike
		$values = $values.append(value)
	}
	$values
}

## The series is long, deterministic and stays inside the value range.
expect {
	values = Series.samples
	values.len() == Series.count
		and values.all(|v| v > 0.0 and v < Series.value_max)
		and generate(3) == generate(3)
}

## Decimation keeps at most two points per bucket, keeps the spikes, and keeps
## every sample of a short range.
expect {
	values = Series.samples
	line = Series.decimate(values, 0, Series.count - 1, Series.buckets)
	spike_y = world_y(values.get(1_200) ?? 0.0)
	short = Series.decimate(values, 10, 19, Series.buckets)
	line.x.len() <= 2 * Series.buckets
		and line.x.len() == line.y.len()
		and line.y.contains(spike_y)
		and short.x.len() == 10
}

## At rest every sample is visible; zoomed in about the middle, only the
## middle is. Overscan pads ±50% around the visible span and stays clamped.
expect {
	rest = Series.visible_range(0.0, 1.0)
	zoomed = Series.visible_range(-378.0, 2.0)
	padded = Series.overscan_range(-378.0, 2.0)
	rest == { first: 0, last: Series.count - 1 }
		and zoomed == { first: 3_000, last: 9_000 }
		and padded.first == 0
		and padded.last == Series.count - 1
		and padded.buckets >= Series.buckets
		and padded.buckets <= Series.buckets * 2
		and Series.y_ticks.len() == 4
}

## Ticks land on round sample numbers inside the plot area.
expect {
	rest = Series.ticks(0.0, 1.0)
	rest.map(|t| t.sample) == [0, 2000, 4000, 6000, 8000, 10000]
		and rest.all(|t| t.screen_x >= Series.plot_left and t.screen_x <= Series.chart_width)
}

## The sparkline window covers the visible part of the chart.
expect Series.window(0.0, 1.0) == { x: 36.0, w: 684.0 } and Series.window(-378.0, 2.0) == { x: 207.0, w: 342.0 }

## Crosshair snapping and deterministic SVG export produce valid output.
expect {
	pt = Series.crosshair_at(378.0, Canvas.viewport_rest)
	readout = Series.format_crosshair(pt)
	svg = Charts.Core.emit_svg(Series.vector_scene(Canvas.viewport_rest), {})
	pt.snapped_index == 6_000
		and readout.contains("6,000")
		and svg.contains("<svg ")
		and svg.contains("<polyline ")
		and svg.contains("Sensor readings")
}
