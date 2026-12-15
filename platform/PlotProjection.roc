## Map measurements to local drawing coordinates without losing nearby observations.
PlotProjection := [].{
	Scale : { low : F64, high : F64, start : F32, end : F32 }

	## Interpolate around a local origin, halving opposite extremes before subtraction.
	project : Scale, F64 -> F32
	project = |scale, value| {
		span = scale.high - scale.low
		t = if span == 0.0 {
			0.5
		} else if span.is_finite() {
			(value - scale.low) / span
		} else {
			(value * 0.5 - scale.low * 0.5) / (scale.high * 0.5 - scale.low * 0.5)
		}
		scale.start + t.max(0.0).min(1.0).to_f32_wrap() * (scale.end - scale.start)
	}
}

## Projection handles constant domains, mixed extremes and small differences on a large origin.
expect {
	axis = { low: 1.0e15, high: 1.0e15 + 1.0, start: 10.0, end: 110.0 }
	PlotProjection.project(axis, 1.0e15 + 0.5) == 60.0 and PlotProjection.project({ ..axis, low: -1.0e308, high: 1.0e308 }, 0.0) == 60.0 and PlotProjection.project({ ..axis, high: axis.low }, axis.low) == 60.0
}
