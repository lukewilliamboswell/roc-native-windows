## A long deterministic time series and the pure work that draws it: min-max
## decimation of the visible samples to the chart's width, axis ticks for the
## visible range, and the sparkline's window over the whole series.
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

	## Height of the axis strip at the top of the chart.
	axis_height : F32
	axis_height = 24.0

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

	## First and last visible sample at viewport (`tx`, `scale`).
	visible_range : F32, F32 -> { first : U64, last : U64 }
	visible_range = |tx, scale| {
		s = scale.max(0.000_001)
		lo = (0.0 - tx) / s
		hi = (Series.chart_width - tx) / s
		{ first: sample_at(lo), last: sample_at(hi) }
	}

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
	## in sparkline DIPs.
	window : F32, F32 -> { x : F32, w : F32 }
	window = |tx, scale| {
		s = scale.max(0.000_001)
		lo = ((0.0 - tx) / s).max(0.0)
		hi = ((Series.chart_width - tx) / s).min(Series.chart_width)
		{ x: lo, w: (hi - lo).max(2.0) }
	}
}

## World `x` of sample `index`.
world_x : U64 -> F32
world_x = |index| index.to_f32() * Series.chart_width / Series.count.to_f32()

## World `y` of a value: the top of the plot is just below the axis strip.
world_y : F32 -> F32
world_y = |value| {
	top = Series.axis_height + 8.0
	bottom = Series.chart_height - 8.0
	bottom - value.max(0.0).min(Series.value_max) * (bottom - top) / Series.value_max
}

## The sample at world `x`, clamped to the series.
sample_at : F32 -> U64
sample_at = |x| {
	raw = (x * Series.count.to_f32() / Series.chart_width).to_f64()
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
## middle is.
expect {
	rest = Series.visible_range(0.0, 1.0)
	zoomed = Series.visible_range(-360.0, 2.0)
	rest == { first: 0, last: Series.count - 1 } and zoomed == { first: 3_000, last: 9_000 }
}

## Ticks land on round sample numbers inside the chart.
expect {
	rest = Series.ticks(0.0, 1.0)
	rest.map(|t| t.sample) == [0, 2000, 4000, 6000, 8000, 10000]
		and rest.all(|t| t.screen_x >= 0.0 and t.screen_x <= Series.chart_width)
}

## The sparkline window covers the visible part of the chart.
expect Series.window(0.0, 1.0) == { x: 0.0, w: 720.0 } and Series.window(-360.0, 2.0) == { x: 180.0, w: 360.0 }
